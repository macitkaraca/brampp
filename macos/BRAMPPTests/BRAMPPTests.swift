import XCTest
@testable import BRAMPP

/// Saf mantık fonksiyonları için birim testler.
/// Bu turlarda düzelttiğimiz regresyonların (UTF-8 bölünme, port ayrıştırma,
/// domain doğrulama, Codable geri uyumluluk) tekrar oluşmasını engeller.
@MainActor
final class BRAMPPTests: XCTestCase {

    // MARK: - Shell.decodeUTF8Prefix

    func testDecodeUTF8_ASCII() {
        var d = Data("Hello".utf8)
        XCTAssertEqual(Shell.decodeUTF8Prefix(&d), "Hello")
        XCTAssertTrue(d.isEmpty)
    }

    func testDecodeUTF8_MultibyteByteByByte() {
        // 🍺 (4 bayt) tek tek gelir — hiçbir bayt atılmamalı
        var pending = Data()
        var out = ""
        for byte in Array("🍺".utf8) {
            pending.append(byte)
            out += Shell.decodeUTF8Prefix(&pending)
        }
        XCTAssertEqual(out, "🍺")
        XCTAssertTrue(pending.isEmpty)
    }

    func testDecodeUTF8_MixedTurkishAndEmojiChunks() {
        let s = "Ağrı ─ İçişleri ✅ 🎉"
        let all = Array(s.utf8)
        var pending = Data()
        var out = ""
        var idx = 0
        for cs in [1, 3, 2, 5, 1, 4, 2, 7, 3, 1, 1, 1, 9, 2] {
            let end = min(idx + cs, all.count)
            if idx < end { pending.append(contentsOf: all[idx..<end]); out += Shell.decodeUTF8Prefix(&pending); idx = end }
        }
        if idx < all.count { pending.append(contentsOf: all[idx...]) }
        out += Shell.decodeUTF8Prefix(&pending)
        if !pending.isEmpty { out += String(decoding: pending, as: UTF8.self) }
        XCTAssertEqual(out, s)
    }

    func testDecodeUTF8_InvalidByte() {
        var d = Data([0x41, 0x42, 0xFF, 0x43])   // AB<invalid>C
        let out = Shell.decodeUTF8Prefix(&d)
        XCTAssertTrue(out.hasPrefix("AB"))
        XCTAssertTrue(out.hasSuffix("C"))
    }

    // MARK: - Shell.quote

    func testShellQuote_Apostrophe() {
        XCTAssertEqual(Shell.quote("O'Brien"), "'O'\\''Brien'")
        XCTAssertEqual(Shell.quote("/Users/x/site"), "'/Users/x/site'")
    }

    // MARK: - WebServerPorts.portSuffix

    func testPortSuffix_StandardPorts() {
        XCTAssertEqual(WebServerPorts.portSuffix(443, https: true), "")
        XCTAssertEqual(WebServerPorts.portSuffix(80, https: false), "")
    }

    func testPortSuffix_NonStandard() {
        XCTAssertEqual(WebServerPorts.portSuffix(8443, https: true), ":8443")
        XCTAssertEqual(WebServerPorts.portSuffix(8080, https: false), ":8080")
        XCTAssertEqual(WebServerPorts.portSuffix(443, https: false), ":443")   // http'de 443 standart değil
    }

    // MARK: - DomainManager.isValidDomainName

    func testDomainName_Valid() {
        for name in ["myproject.local", "api.test", "a.b.c.dev", "site-1.local", "x.io"] {
            XCTAssertTrue(DomainManager.isValidDomainName(name), "geçerli olmalı: \(name)")
        }
    }

    func testDomainName_Invalid() {
        for name in ["", " ", "boşluk lu.local", "tırnak'lı.local", "slash/lı.local",
                     ".baştaNokta", "sondaNokta.", "-.local", "a..b"] {
            XCTAssertFalse(DomainManager.isValidDomainName(name), "geçersiz olmalı: \(name)")
        }
    }

    // MARK: - DomainManager.isValidDocumentRoot

    /// Bu değer Apache/nginx direktiflerinin İÇİNE gömülüyor — config enjeksiyonuna
    /// açık karakterler sınırda reddedilmeli.
    func testDocumentRoot_Valid() {
        // Tek tırnak gerçek yollarda geçer ve Shell.quote onu doğru kaçırır → GEÇERLİ kalmalı
        for p in ["/Users/me/Sites/app", "/Volumes/Disk 1/proje", "/Users/me/O'Brien/site"] {
            XCTAssertTrue(DomainManager.isValidDocumentRoot(p), "geçerli olmalı: \(p)")
        }
    }

    func testDocumentRoot_RejectsConfigInjection() {
        for p in [
            "",                                   // boş
            "goreli/yol",                         // mutlak değil
            "/Users/me/\"quoted\"",               // direktifi kapatır
            "/Users/me/$HOME/site",               // nginx değişkeni ($ kaçışı yok)
            "/Users/me/site;root /etc",           // nginx direktif ayracı
            "/Users/me/site{}",                   // nginx blok sözdizimi
            "/Users/me/site\nDocumentRoot /etc",  // satır sonu → direktif enjeksiyonu
            // Kabuk metakarakterleri: bu değer start.sh ve kurulum script'lerine de giriyor
            "/Users/me/site`touch /tmp/x`",        // ters tırnak → komut ikamesi
            "/Users/me/site|whoami",               // boru
            "/Users/me/site&whoami",               // arka plan / zincirleme
            "/Users/me/site(sub)",                 // alt kabuk
            "/Users/me/site>out"                   // yönlendirme
        ] {
            XCTAssertFalse(DomainManager.isValidDocumentRoot(p), "reddedilmeli: \(p.debugDescription)")
        }
    }

    // MARK: - Domain Codable (lossy decode + round-trip)

    func testDomainList_RoundTrip() throws {
        let d = Domain.php(name: "test.local", version: .v83, ssl: true, webServer: .apache)
        let list = DomainList(domains: [d])
        let data = try JSONEncoder().encode(list)
        let decoded = try JSONDecoder().decode(DomainList.self, from: data)
        XCTAssertEqual(decoded.domains.count, 1)
        XCTAssertEqual(decoded.domains.first?.name, "test.local")
        XCTAssertEqual(decoded.droppedCount, 0)
    }

    func testDomain_isEnabled_BackwardCompatAndRoundTrip() throws {
        // Eski kayıtta isEnabled alanı YOK → true varsayılmalı (mevcut domainler
        // güncelleme sonrası pasifleşmiş görünmemeli)
        let legacy = """
        { "id": "\(UUID().uuidString)", "name": "eski.local", "platform": "php",
          "sslEnabled": false, "createdAt": 0 }
        """
        let d1 = try JSONDecoder().decode(Domain.self, from: Data(legacy.utf8))
        XCTAssertTrue(d1.isEnabled, "eski kayıt varsayılan etkin olmalı")

        // Round-trip: isEnabled=false korunmalı
        var d2 = Domain.php(name: "yeni.local", version: .v83, ssl: false, webServer: .nginx)
        d2.isEnabled = false
        let data = try JSONEncoder().encode(d2)
        let back = try JSONDecoder().decode(Domain.self, from: data)
        XCTAssertFalse(back.isEnabled, "isEnabled=false round-trip'te korunmalı")
    }

    func testDomainList_LossyDecode_SkipsCorruptRecord() throws {
        // İki kayıt: biri geçerli, biri bozuk (platform alanı geçersiz).
        // Bozuk olan atlanmalı, geçerli olan yüklenmeli — TÜM liste düşmemeli.
        let json = """
        {
          "lastUpdated": 0,
          "domains": [
            { "id": "\(UUID().uuidString)", "name": "iyi.local", "platform": "php",
              "sslEnabled": true, "createdAt": 0 },
            { "id": "\(UUID().uuidString)", "name": "bozuk.local", "platform": "GEÇERSİZ_PLATFORM",
              "sslEnabled": true, "createdAt": 0 }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(DomainList.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.domains.count, 1)
        XCTAssertEqual(decoded.domains.first?.name, "iyi.local")
        XCTAssertEqual(decoded.droppedCount, 1)   // bir bozuk kayıt atlandı
    }

    func testDomainList_ContainerCorruption_Throws() {
        // 'domains' null / eksik / dizi-değil → decode THROW etmeli ki çağıran
        // catch'e düşüp .corrupt.bak yedeği alsın. Sessizce [] dönerse sonraki
        // kaydetme dosyayı boş listeyle ezer (toplu veri kaybı).
        for bad in [
            #"{"lastUpdated": 0, "domains": null}"#,
            #"{"lastUpdated": 0}"#,
            #"{"lastUpdated": 0, "domains": {"a": 1}}"#
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(DomainList.self, from: Data(bad.utf8)),
                                 "konteyner bozukluğu throw etmeli: \(bad)")
        }
    }

    func testDomain_UnknownVersionValue_FieldNilsRecordSurvives() throws {
        // Tanınmayan sürüm değeri ("9.9") TÜM kaydı düşürmemeli — alan nil'e düşmeli
        let json = """
        { "id": "\(UUID().uuidString)", "name": "gelecek.local", "platform": "php",
          "phpVersion": "9.9", "sslEnabled": true, "createdAt": 0 }
        """
        let d = try JSONDecoder().decode(Domain.self, from: Data(json.utf8))
        XCTAssertEqual(d.name, "gelecek.local")
        XCTAssertNil(d.phpVersion, "bilinmeyen sürüm nil'e düşmeli, kaydı öldürmemeli")
    }

    func testDomain_BackwardCompat_MissingNewFields() throws {
        // Eski format: yeni alanlar (customDocumentRoot, http2Enabled vb.) yok → varsayılanlar
        let json = """
        { "id": "\(UUID().uuidString)", "name": "eski.local", "platform": "php",
          "sslEnabled": false, "createdAt": 0 }
        """
        let d = try JSONDecoder().decode(Domain.self, from: Data(json.utf8))
        XCTAssertEqual(d.name, "eski.local")
        XCTAssertEqual(d.webServer, .apache)            // varsayılan
        XCTAssertNil(d.customDocumentRoot)              // yeni alan → nil
        XCTAssertTrue(d.websocketEnabled)               // yeni alan → true varsayılan
    }

    // MARK: - Domain.sitePath (customDocumentRoot)

    func testDomain_SitePath_DefaultVsCustom() {
        let d1 = Domain.php(name: "a.local")
        XCTAssertTrue(d1.sitePath.hasSuffix("/Sites/a.local"))

        var d2 = Domain.php(name: "b.local")
        d2.customDocumentRoot = "/custom/root"
        XCTAssertEqual(d2.sitePath, "/custom/root")
    }

    // MARK: - AppSettings defaults + backward-compat

    func testAppSettings_Defaults() {
        let s = AppSettings()
        XCTAssertFalse(s.autoStartServices)
        XCTAssertTrue(s.autoStartServiceIds.isEmpty)   // "son çalışanlar" yerine seçili liste (varsayılan boş)
        XCTAssertTrue(s.installPromptAutoConfirm)
        XCTAssertEqual(s.installPromptAutoConfirmSeconds, 10)
        XCTAssertTrue(s.startPHPOnWebServerStart)
    }

    func testAppSettings_BackwardCompat_EmptyJSON() throws {
        // Boş JSON → tüm alanlar varsayılana düşmeli (eski ayar dosyaları)
        let s = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(s.autoRefreshInterval, 30)
        XCTAssertEqual(s.installPromptAutoConfirmSeconds, 10)
    }

    // MARK: - PHPVersion / Platform mappings

    func testPHPVersion_Ports() {
        XCTAssertEqual(PHPVersion.v81.port, 9081)
        XCTAssertEqual(PHPVersion.v83.port, 9083)
        XCTAssertEqual(PHPVersion.v84.port, 9084)
        XCTAssertEqual(PHPVersion.v85.port, 9085)
        XCTAssertEqual(PHPVersion.v86.port, 9086)
        // Port tablosunda unutulan bir sürüm sessizce 8.3'ün portunu alırdı.
        XCTAssertEqual(Set(PHPVersion.allCases.map(\.port)).count, PHPVersion.allCases.count)
    }

    func testPHPVersion_BrewService() {
        XCTAssertEqual(PHPVersion.v85.brewService, "php@8.5")
        for v in PHPVersion.allCases {
            XCTAssertEqual(Service.defaultServices.first { $0.id == v.brewService }?.port, v.port, "\(v) servis listesinde yok")
        }
    }

    /// Varsayılan PHP tek yerde yazılır: sihirbaz, yeni site, veritabanı araçları ve sürümü yazmayan kayıt aynı sürümü kullanmalı.
    /// Bir yer eskide kalsaydı site, kurulmamış bir PHP'nin portuna yönlenirdi.
    func testDefaultPHP_IsOneConstantEverywhere() throws {
        let v = PHPVersion.standard, site = Domain.php(name: "magaza.test"); var unnamed = site; unnamed.phpVersion = nil
        XCTAssertEqual(v, .v85)
        XCTAssertEqual(site.phpVersion, v)
        XCTAssertEqual(PathConfig.Ports.phpPort(version: "9.9"), v.port)
        for text in [VHostTemplates.generate(for: unnamed), VHostTemplates.phpmyadminConfig(), VHostTemplates.adminerApacheConfig()] { XCTAssertTrue(text.contains("127.0.0.1:\(v.port)"), String(text.prefix(80))) }
        XCTAssertTrue(PHPVersion.preferred == v || !v.isInstalled)
        let files = try appSourceFiles(), wizard = try XCTUnwrap(files.first { $0.path.hasSuffix("/SetupWizardView.swift") }?.text)
        for old in ["8.3", "9083", "php83"] { XCTAssertFalse(wizard.contains(old), "sihirbazda sabit sürüm: \(old)") }
        // Kurulu olmayan sürüm seçili gelmemeli.
        XCTAssertTrue(PHPVersion.preferred.isInstalled || PHPVersion.allCases.allSatisfy { !$0.isInstalled })
        for name in ["/DomainsTabView.swift", "/MCPServer.swift", "/PHPExtensionManager.swift"] { XCTAssertTrue(try XCTUnwrap(files.first { $0.path.hasSuffix(name) }?.text).contains(".preferred"), name) }
    }

    /// localhost'un dosyalarında PHP'nin PORTU yazılıdır. Yalnız o değişmeli: elle eklenmiş satır, başka bir sunucunun portu ve
    /// yorumdaki örnek adres yerinde kalmalı.
    func testLocalhostPHP_ChangesOnlyTheFPMPort() {
        let apache = """
        Listen 9083
        <FilesMatch \\.php$>
            SetHandler "proxy:fcgi://127.0.0.1:9083"
        </FilesMatch>
        ProxyPass /uygulama http://127.0.0.1:9083/
        SetHandler "proxy:fcgi://127.0.0.1:19083"
        SetHandler "proxy:unix:/opt/homebrew/var/run/x.sock|fcgi://localhost"
        """
        XCTAssertEqual(PHPFPMConfigManager.retarget(apache, to: 9085), apache.replacingOccurrences(of: "proxy:fcgi://127.0.0.1:9083", with: "proxy:fcgi://127.0.0.1:9085"))
        let nginx = "listen 9083;\nfastcgi_pass   127.0.0.1:9083;\nfastcgi_pass 127.0.0.1:9081;\nfastcgi_pass 127.0.0.1:9000;"
        XCTAssertEqual(PHPFPMConfigManager.retarget(nginx, to: 9085), "listen 9083;\nfastcgi_pass   127.0.0.1:9085;\nfastcgi_pass 127.0.0.1:9085;\nfastcgi_pass 127.0.0.1:9000;")
        for text in [VHostTemplates.apacheLocalhostDefault(phpPort: 9083), VHostTemplates.phpmyadminConfig(phpPort: 9083), VHostTemplates.adminerApacheConfig(phpPort: 9083)] {
            let new = PHPFPMConfigManager.retarget(text, to: 9085); XCTAssertTrue(new.contains("127.0.0.1:9085") && !new.contains("127.0.0.1:9083"))
            XCTAssertEqual(PHPFPMConfigManager.retarget(new, to: 9085), new)
        }
    }

    /// Ana dosyaya elle yazılmış site kendi PHP'sinde kalmalı: sormadan 8.5'e geçen eski bir uygulama bozulabilir.
    func testLocalhostPHP_LeavesHandWrittenSitesAlone() {
        func apache(_ port: Int) -> String { """
        <FilesMatch \\.php$>
            SetHandler "proxy:fcgi://127.0.0.1:\(port)"
        </FilesMatch>
        <VirtualHost *:80>
            ServerName eski.test
            SetHandler "proxy:fcgi://127.0.0.1:9083"
        </VirtualHost>
          <VirtualHost _default_:443>
            ServerName www.example.com:443
            SetHandler "proxy:fcgi://127.0.0.1:\(port)"
          </VirtualHost>
        <VirtualHost *:80>
            ServerName localhost
            SetHandler "proxy:fcgi://127.0.0.1:\(port)"
        </VirtualHost>
        SetHandler "proxy:fcgi://127.0.0.1:\(port)"
        """ }
        XCTAssertEqual(PHPFPMConfigManager.retarget(apache(9083), to: 9085), apache(9085))

        let generated = NginxConfigManager.buildMainConfig(sslAvailable: true, adminerAvailable: true, httpPort: 8080, httpsPort: 8443)
        let old = PHPFPMConfigManager.retarget(generated, to: 9083), own = """
            server {
                listen 8081;
                server_name eski.test;
                location ~ \\.php$ {
                    fastcgi_pass   127.0.0.1:9083;
                }
            }

        """
        XCTAssertEqual(old.components(separatedBy: "127.0.0.1:9083;").count, 7, "http ve https: site, phpMyAdmin, Adminer")
        func with(_ text: String) -> String { text.replacingOccurrences(of: "    # ─── Virtual Hosts", with: own + "    # ─── Virtual Hosts") }
        let new = PHPFPMConfigManager.retarget(with(old), to: 9085)
        XCTAssertEqual(new, with(PHPFPMConfigManager.retarget(old, to: 9085)))
        XCTAssertEqual(new.components(separatedBy: "127.0.0.1:9083;").count, 2)
        // tek satıra yazılmış bloklar
        let lines = "http {\nserver { server_name eski.test; location / { fastcgi_pass 127.0.0.1:9083; } }\n  server { listen 80; server_name localhost; location / { fastcgi_pass 127.0.0.1:9083; } }\n}\n"
        XCTAssertEqual(PHPFPMConfigManager.retarget(lines, to: 9085), "http {\nserver { server_name eski.test; location / { fastcgi_pass 127.0.0.1:9083; } }\n  server { listen 80; server_name localhost; location / { fastcgi_pass 127.0.0.1:9085; } }\n}\n")
    }

    /// Sunucu açılırken bütün dosyaları okur; açılış anı bilinmezse yüklü site paylaşılamaz sayılırdı. Alt süreçler sonradan
    /// doğduğu için aynı adlıların en eskisi sayılır (`cfprefsd` her Mac'te birden çok kez çalışır).
    func testServerStart_IsTheStartOfItsOldestProcess() async throws {
        let r = await Shell.bashAsync("LC_ALL=C ps -axo lstart=,comm= | grep '/cfprefsd$' | sed 's| */usr.*||'")
        let format = DateFormatter(); format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        let starts = r.output.split(separator: "\n").compactMap { format.date(from: $0.split(separator: " ").joined(separator: " ")) }
        XCTAssertGreaterThan(starts.count, 1, r.output)
        let start = await Shell.startDate(of: "cfprefsd"), none = await Shell.startDate(of: "bramppyok")
        XCTAssertEqual(try XCTUnwrap(start).timeIntervalSince1970, try XCTUnwrap(starts.min()).timeIntervalSince1970, accuracy: 1.5)
        XCTAssertNil(none)
    }

    /// phpMyAdmin ve Adminer'in sınırları yalnız kendi klasörlerinde geçer: bölümün dışına yazılan satır bütün siteleri değiştirirdi.
    func testDatabaseTools_AcceptLargeFilesWithoutChangingSites() throws {
        let sections = PHPSitePools.toolLimits.components(separatedBy: "\n[PATH="), folders = [PathConfig.phpmyadminDir, PathConfig.adminerDir]
        XCTAssertFalse(sections[0].contains("="), "bölümden önce ayar olmamalı")
        XCTAssertEqual(sections.dropFirst().map { String($0.prefix { $0 != "]" }) }, folders)
        for section in sections.dropFirst() {
            func bytes(_ name: String) throws -> Int { try XCTUnwrap(PHPExtensionManager.iniValue(name, in: section).flatMap(Domain.bytes)) }
            XCTAssertGreaterThan(try bytes("post_max_size"), try bytes("upload_max_filesize"), "form alanları da sayılır")
            XCTAssertEqual(PHPExtensionManager.iniValue("max_execution_time", in: section), "3600")
        }
        let adminer = sections[2]       // dosyayı iki kez belleğe alır: 2 GB'lık dosya yarıda kesiliyordu
        let memory = try XCTUnwrap(PHPExtensionManager.iniValue("memory_limit", in: adminer).flatMap(Domain.bytes))
        XCTAssertGreaterThan(memory, 2 * (try XCTUnwrap(PHPExtensionManager.iniValue("upload_max_filesize", in: adminer).flatMap(Domain.bytes))) + (64 << 20))

        let config = NginxConfigManager.buildMainConfig(sslAvailable: true, adminerAvailable: true)
        XCTAssertEqual(config.components(separatedBy: "client_max_body_size 0;").count, 2)
        XCTAssertEqual(NginxConfigManager.allowingUploads(config), config)
        let old = "worker_processes 1;\n\nhttp {\n    include mime.types;\n    # elle\n}\n", new = NginxConfigManager.allowingUploads(old)
        XCTAssertTrue(new.contains("    fastcgi_read_timeout 3600s;\n\n    include mime.types;\n    # elle\n}"), new)
        for own in ["client_max_body_size 64m;", "fastcgi_read_timeout 90s;"] {     // aynı satır iki kez yazılırsa Nginx açılmaz
            let kept = old.replacingOccurrences(of: "# elle", with: own); XCTAssertEqual(NginxConfigManager.allowingUploads(kept), kept)
        }
    }

    /// Boş parolaya yalnızca bu Mac'teki MySQL ve PostgreSQL'de, yalnızca localhost'ta açılan Adminer'in kendi isteğinde izin
    /// verilir. Başka her durumda karar Adminer'indir: gevşek kuralla başka bir web sitesi root olarak SQL çalıştırabiliyordu.
    func testAdminerPlugin_AllowsEmptyPasswordOnlyForDatabasesOnThisMac() throws {
        let php = PHPVersion.allCases.map { PathConfig.phpBin(version: $0.rawValue) }.first(where: FileHelper.exists)
        guard let php else { throw XCTSkip("PHP kurulu değil") }
        let file = NSTemporaryDirectory() + "brampp-adminer-\(UUID().uuidString).php"
        XCTAssertTrue(FileHelper.write(try XCTUnwrap(Adminer.resource("brampp.php")), to: file)); defer { FileHelper.remove(file) }
        func login(_ server: String, _ password: String = "", driver: String = "pgsql", site: String? = "same-origin", host: String = "localhost",
                   method: String = "POST", query: String = "") -> String {
            let code = """
                error_reporting(E_ALL); define('Adminer\\LANG', 'tr'); define('Adminer\\DRIVER', $argv[2]); define('Adminer\\SERVER', $argv[3]);
                $_SERVER['HTTP_HOST'] = $argv[6]; $_SERVER['REQUEST_METHOD'] = $argv[7]; parse_str($argv[8], $_GET); if ($argv[5] !== '-') { $_SERVER['HTTP_SEC_FETCH_SITE'] = $argv[5]; }
                require $argv[1]; $p = new AdminerBrampp; echo $p->description() === '' ? 'açıklama yok' : var_export($p->login('root', $argv[4]), true);
                """
            let r = Shell.run(php, arguments: ["-n", "-d", "display_errors=1", "-r", code, "--", file, driver, server, password, site ?? "-", host, method, query])
            return (r.output + r.error).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for server in ["", "localhost", "LOCALHOST:5433", "127.0.0.1", "127.0.0.1:5432", "[::1]:5432", ":/tmp"] {
            XCTAssertEqual(login(server), "true", server)
        }
        for driver in ["server", "sqlite"] {        // MariaDB phpMyAdmin'in işi: boş parola geçmez, giriş sayfasına döner
            XCTAssertEqual(login("127.0.0.1:3306", driver: driver), "NULL", driver)
            XCTAssertEqual(login("127.0.0.1:3306", driver: driver, method: "GET", query: "username=root&db=information_schema"), "", driver)
        }
        for server in ["db.ornek.test", "127.0.0.1.ornek.test", "localhost.ornek.test:3306", "192.168.1.20:3306", "127.0.0.10", "::ffff:192.168.1.20"] {
            XCTAssertEqual(login(server), "NULL", server)
        }
        XCTAssertEqual(login("127.0.0.1", "0"), "NULL", "parola verildiyse eklenti karışmaz")
        for host in ["localhost", "localhost:8443", "127.0.0.1", "[::1]:8080"] {
            for site in ["same-origin", "none"] { XCTAssertEqual(login("127.0.0.1", site: site, host: host), "true", host + site) }
        }
        XCTAssertEqual(login("127.0.0.1", site: nil), "NULL", "başlık yok")
        for site in ["same-site", "cross-site"] {       // boş yanıt: istek Adminer'e ulaşmadan yönlendirildi
            XCTAssertEqual(login("127.0.0.1", site: site), "", site)
            XCTAssertEqual(login("127.0.0.1", site: site, method: "GET", query: "username=root&sql=drop"), "", site)
            XCTAssertEqual(login("127.0.0.1", site: site, method: "GET"), "NULL", "bağlantıyla açılan boş giriş sayfası")
        }
        XCTAssertEqual(login("127.0.0.1", site: "none", method: "GET", query: "pgsql=127.0.0.1:5432&username=postgres"), "true", "yer iminden açılan sayfa")
        for host in ["projem.test", "localhost.ornek.test", ""] { XCTAssertEqual(login("127.0.0.1", host: host), "NULL", host) }
    }

    /// Eklentiler ve görünüm uygulamanın içinde olmalı; hepsi geçerli PHP.
    func testAdminer_FilesAreBundled() throws {
        for name in Adminer.plugins.map({ "\($0).php" }) + ["adminer.css", "adminer-theme-LICENSE.txt"] { XCTAssertFalse((Adminer.resource(name) ?? "").isEmpty, name) }
        let text = (Adminer.plugins.map { "\($0).php" } + ["adminer.css"]).compactMap(Adminer.resource).joined()
        XCTAssertFalse(text.contains("Vítejte") || text.contains("Přihlášení"), "temanın Çekçe giriş yazıları")
    }

    /// Özeti tutmayan indirme kurulu Adminer'in yerine geçmez, arkada dosya da bırakmaz.
    func testAdminerInstall_KeepsTheOldFileWhenTheDownloadIsWrong() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("brampp adm \(UUID().uuidString.prefix(6))").path
        XCTAssertTrue(FileHelper.createDirectory(folder)); defer { FileHelper.remove(folder) }
        let source = "\(folder)/kaynak.php", target = "\(folder)/index.php"
        func install(checksum: String) async -> Shell.Result {
            await Shell.bashAsync(Adminer.installScript.replacingOccurrences(of: PathConfig.adminerFile, with: target)
                .replacingOccurrences(of: Adminer.address, with: URL(fileURLWithPath: source).absoluteString).replacingOccurrences(of: Adminer.checksum, with: checksum))
        }
        XCTAssertTrue(FileHelper.write("yeni", to: source) && FileHelper.write("eski", to: target))
        let bad = await install(checksum: Adminer.checksum)
        XCTAssertFalse(bad.isSuccess); XCTAssertEqual(FileHelper.readString(target), "eski")
        let good = await install(checksum: Shell.run("/usr/bin/shasum", arguments: ["-a", "256", source]).output.components(separatedBy: " ")[0])
        XCTAssertTrue(good.isSuccess, good.error); XCTAssertEqual(FileHelper.readString(target), "yeni")
        XCTAssertFalse(FileHelper.exists(target + ".new"))
    }

    /// `php@8.6`, `php` formülünün takma adıdır: ayarı kendi klasöründe durur, kaldırılırken `php` paketi kaldırılır.
    func testPHP86_IsAnAliasOfPhp() throws {
        XCTAssertEqual(PHPFPMConfigManager.listenPort(in: PHPFPMConfigManager.normalized("[www]\nlisten = 127.0.0.1:9000\n", version: "8.6")), 9086)
        let script = ServiceManager.uninstallScript(serviceID: "php@8.6", serviceName: "PHP 8.6", brewName: "php", brewPrefix: "/brewtest", port: 9086)
        XCTAssertTrue(script.contains("brew uninstall --force php") && !script.contains("--force php@"), "kurulu paketin adı verilmeli")
        XCTAssertFalse(script.contains("/brewtest/etc/php/8.5"))
        let php86 = try XCTUnwrap(Service.defaultServices.first { $0.id == "php@8.6" })
        XCTAssertEqual(BrewUpdates.replacement(by: [.init(name: "php", current: "8.6.1", latest: "8.7.0")], services: [php86],
                                               kegs: ["php@8.6": .init(formula: "php", version: "8.6.1")]),
                       .replaces(service: "PHP 8.6", package: "php", version: "8.7.0", command: "brew services stop php && brew install php@8.6"))
    }

    /// Homebrew'un kurmadığı sürüm önerilmez. Kaldırılmış tek bir ad bütün yanıtı düşürür, adı hatadan okunur.
    func testBrewAvailability_ReadsDisabledAndMissingFormulae() {
        let json = #"{"formulae":[{"name":"php@8.1","aliases":[],"disabled":true},{"name":"php","aliases":["php@8.6"],"disabled":false},{"name":"eski","aliases":["eski@1"],"disabled":true}],"casks":[]}"#
        XCTAssertEqual(BrewUpdates.parseDisabled(json), ["php@8.1", "eski", "eski@1"])
        XCTAssertEqual(BrewUpdates.parseDisabled(#"{"formulae":[]}"#), [])
        for broken in ["", "Error: x", "{"] { XCTAssertNil(BrewUpdates.parseDisabled(broken)) }
        XCTAssertEqual(BrewUpdates.missingFormula(#"Error: No available formula with the name "node@18". Did you mean node, node@24 or node@22?"#), "node@18")
        XCTAssertNil(BrewUpdates.missingFormula("Error: Permission denied"))
    }

    /// Xdebug yeni PHP'ye geç gelir; pecl bunu standart çıktıya yazar.
    func testPeclReason_NamesTheUnsupportedPHP() {
        let r = Shell.Result(output: "pecl/xdebug requires PHP (version >= 8.0.0, version <= 8.5.99), installed version is 8.6.1\nNo valid packages found\ninstall failed", error: "", exitCode: 1)
        XCTAssertTrue(PHPExtensionManager.peclReason(r).contains("version <= 8.5.99"))
        XCTAssertEqual(PHPExtensionManager.peclReason(.init(output: "a\n\n", error: "derlenemedi", exitCode: 1)), "derlenemedi")
        XCTAssertEqual(PHPExtensionManager.peclReason(.init(output: "", error: "", exitCode: 7)), "7")
    }

    func testWebServer_RecommendedByPlatform() {
        XCTAssertEqual(WebServer.recommended(for: .php), .apache)
        XCTAssertEqual(WebServer.recommended(for: .static_), .apache)
        XCTAssertEqual(WebServer.recommended(for: .nodejs), .nginx)
        XCTAssertEqual(WebServer.recommended(for: .python), .nginx)
        XCTAssertEqual(WebServer.recommended(for: .dotnet), .nginx)
    }

    // MARK: - VHostTemplates (SSL koşullu üretim)

    func testVHost_ApachePHP_SSLDisabled_NoHTTPSBlock() {
        let d = Domain.php(name: "nossl.local", ssl: false, webServer: .apache)
        let cfg = VHostTemplates.generate(for: d)
        XCTAssertFalse(cfg.contains("SSLEngine on"), "SSL kapalıyken SSL bloğu üretilmemeli")
        XCTAssertFalse(cfg.contains(":443>"), "SSL kapalıyken 443 vhost'u olmamalı")
    }

    func testVHost_ApachePHP_SSLEnabled_HasHTTPSBlock() {
        let d = Domain.php(name: "ssl.local", ssl: true, webServer: .apache)
        let cfg = VHostTemplates.generate(for: d)
        XCTAssertTrue(cfg.contains("SSLEngine on"), "SSL açıkken SSL bloğu üretilmeli")
    }

    func testVHost_NginxProxy_SSLDisabled_NoSSLListen() {
        let d = Domain.nodejs(name: "node.local", port: 3005, ssl: false, webServer: .nginx)
        let cfg = VHostTemplates.generate(for: d)
        XCTAssertFalse(cfg.contains("ssl_certificate"), "SSL kapalıyken ssl_certificate olmamalı")
    }

    // MARK: - Uygulama-kapalı 503 sayfası

    func testVHost_ProxyTemplates_HaveAppDownPage() {
        // Nginx proxy → error_page + @app_down
        let n = Domain.nodejs(name: "n.local", port: 3005, ssl: true, webServer: .nginx)
        let ncfg = VHostTemplates.generate(for: n)
        XCTAssertTrue(ncfg.contains("error_page 502 503 504"), "nginx proxy'de error_page olmalı")
        XCTAssertTrue(ncfg.contains("@app_down"), "nginx proxy'de @app_down location olmalı")

        // Apache proxy → ErrorDocument 503
        var a = n; a.webServer = .apache
        let acfg = VHostTemplates.generate(for: a)
        XCTAssertTrue(acfg.contains("ErrorDocument 503"), "apache proxy'de ErrorDocument 503 olmalı")
    }

    func testAppDownHTML_NoQuoteConflicts() {
        // Apache çift tırnak, nginx tek tırnak içine gömer — HTML ikisini de içermemeli
        let html = VHostTemplates.appDownHTML(domain: "x.local")
        XCTAssertFalse(html.contains("\""), "HTML çift tırnak içermemeli (Apache ErrorDocument kırılır)")
        XCTAssertFalse(html.contains("'"), "HTML tek tırnak içermemeli (nginx return kırılır)")
        XCTAssertFalse(html.contains("$"), "HTML $ içermemeli (nginx değişken olarak yorumlar)")
        XCTAssertTrue(html.contains("x.local"))
    }

    // MARK: - FileHelper güvenli config yamalama

    private func tempFile(_ name: String) -> String {
        NSTemporaryDirectory() + "hy-test-\(UUID().uuidString)-\(name)"
    }

    func testAppendLineIfMissing_CommentedLineReactivated() {
        let path = tempFile("conf")
        defer { FileHelper.remove(path) }
        FileHelper.write("Listen 80\n#IncludeOptional /etc/x.conf\nServerName localhost\n", to: path)

        XCTAssertTrue(FileHelper.appendLineIfMissing("IncludeOptional /etc/x.conf", to: path))
        let out = FileHelper.readString(path) ?? ""
        let lines = out.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertTrue(lines.contains("IncludeOptional /etc/x.conf"), "yorumlu satır aktifleştirilmeli")
        XCTAssertFalse(lines.contains("#IncludeOptional /etc/x.conf"), "yorumlu hâli kalmamalı")
        // Eskiden alt-dize eşleşmesi yüzünden HİÇ eklenmiyordu — dosyada tek aktif kopya olmalı
        XCTAssertEqual(lines.filter { $0 == "IncludeOptional /etc/x.conf" }.count, 1)
    }

    func testAppendLineIfMissing_ExactLineNotDuplicated() {
        let path = tempFile("conf")
        defer { FileHelper.remove(path) }
        FileHelper.write("IncludeOptional /etc/x.conf\n", to: path)
        XCTAssertTrue(FileHelper.appendLineIfMissing("IncludeOptional /etc/x.conf", to: path))
        let out = FileHelper.readString(path) ?? ""
        XCTAssertEqual(out.components(separatedBy: "IncludeOptional").count - 1, 1, "satır çoğaltılmamalı")
    }

    func testReadStringDetailed_MissingVsUnreadable() throws {
        // missing
        if case .missing = FileHelper.readStringDetailed(tempFile("yok")) {} else {
            XCTFail("olmayan dosya .missing dönmeli")
        }
        // Latin-1 fallback: UTF-8 olarak geçersiz ama METİN olan içerik okunabilmeli
        // ve kodlaması .isoLatin1 olarak RAPORLANMALI (geri yazarken korunması için).
        // NOT: NUL içeren ikili dosyalar artık .unreadable döner —
        // bkz. testReadStringDetailed_BinaryIsUnreadable.
        let path = tempFile("latin1")
        defer { FileHelper.remove(path) }
        try Data([0x4C, 0x69, 0x73, 0x74, 0x65, 0x6E, 0x20, 0xFE, 0x0A]).write(to: URL(fileURLWithPath: path))  // "Listen þ\n" Latin-1
        if case .ok(let s, let enc) = FileHelper.readStringDetailed(path) {
            XCTAssertTrue(s.hasPrefix("Listen"), "Latin-1 fallback içeriği okumalı")
            XCTAssertEqual(enc, .isoLatin1, "kodlama Latin-1 olarak raporlanmalı")
        } else {
            XCTFail("Latin-1 içerik .ok dönmeli (fallback)")
        }
    }

    func testEnsureApacheModule_CommentedModuleActivated() {
        let path = tempFile("httpd")
        defer { FileHelper.remove(path) }
        FileHelper.write("#LoadModule ssl_module lib/mod_ssl.so\nListen 80\n", to: path)
        XCTAssertTrue(FileHelper.ensureApacheModule("ssl_module", loadPath: "lib/mod_ssl.so", in: path))
        let out = FileHelper.readString(path) ?? ""
        XCTAssertTrue(out.contains("\nListen 80") || out.hasPrefix("LoadModule"), "mevcut içerik korunmalı")
        XCTAssertTrue(out.contains("LoadModule ssl_module lib/mod_ssl.so"))
        XCTAssertFalse(out.contains("#LoadModule ssl_module"))
    }

    func testFileHelperCopy_PreservesTargetOnOverwrite() throws {
        let src = tempFile("src"), dst = tempFile("dst")
        defer { FileHelper.remove(src); FileHelper.remove(dst) }
        FileHelper.write("yeni", to: src)
        FileHelper.write("eski", to: dst)
        XCTAssertTrue(FileHelper.copy(from: src, to: dst))
        XCTAssertEqual(FileHelper.readString(dst), "yeni")
    }

    // MARK: - FileHelper.move (domain rename'in bel kemiği: site/process dizini taşıma)

    func testFileHelperMove_DirectoryWithContents() {
        let base = NSTemporaryDirectory() + "hy-move-\(UUID().uuidString)"
        let oldDir = "\(base)/eski", newDir = "\(base)/yeni"
        defer { FileHelper.remove(base) }
        FileHelper.createDirectory(oldDir)
        FileHelper.write("PID 4242", to: "\(oldDir)/app.pid")
        FileHelper.write("log satırı", to: "\(oldDir)/app.log")
        FileHelper.createDirectory("\(oldDir)/sub")
        FileHelper.write("iç", to: "\(oldDir)/sub/nested.txt")

        XCTAssertTrue(FileHelper.move(from: oldDir, to: newDir), "dizin taşınmalı")
        XCTAssertFalse(FileHelper.exists(oldDir), "eski dizin kalmamalı")
        // İçerik (alt dizin dahil) korunmalı
        XCTAssertEqual(FileHelper.readString("\(newDir)/app.pid"), "PID 4242")
        XCTAssertEqual(FileHelper.readString("\(newDir)/sub/nested.txt"), "iç")
    }

    // MARK: - Yerelleştirme (i18n)

    func testAppLanguage_EffectiveCode() {
        XCTAssertEqual(AppLanguage.tr.effectiveCode, "tr")
        XCTAssertEqual(AppLanguage.en.effectiveCode, "en")
        // .system: sistem TR ise "tr", değilse "en" (fallback) — ikisinden biri olmalı
        XCTAssertTrue(["tr", "en"].contains(AppLanguage.system.effectiveCode))
    }

    func testL10n_CatalogHasBothLanguagesForKeys() {
        // Her katalog anahtarı hem tr hem en içermeli (yarım çeviri olmasın)
        for (key, entry) in L10n.catalog {
            XCTAssertNotNil(entry["tr"], "eksik TR: \(key)")
            XCTAssertNotNil(entry["en"], "eksik EN: \(key)")
        }
    }

    func testLocalizer_Translation() async {
        let loc = Localizer.shared
        // Test uygulaması gerçek tercihlere yazar: kullanıcının seçtiği dil geri konur
        let before = loc.language
        defer { loc.setLanguage(before) }
        loc.setLanguage(.tr)
        XCTAssertEqual(loc.t("tab.domains"), "Alan Adları")
        loc.setLanguage(.en)
        XCTAssertEqual(loc.t("tab.domains"), "Domains")
        // Bilinmeyen anahtar çökmemeli (DEBUG'da ⟨key⟩, aksi halde key döner)
        XCTAssertFalse(loc.t("bilinmeyen.anahtar.xyz").isEmpty)

    }

    func testFileHelperMove_FailsWhenTargetExists() {
        // rename akışı hedefi ÖNCE remove eder; move'un hedef varken sessizce
        // üzerine yazmaması beklenir (aksi halde veri kaybı gizlenir).
        let base = NSTemporaryDirectory() + "hy-move2-\(UUID().uuidString)"
        let a = "\(base)/a", b = "\(base)/b"
        // Test barındırıcısı BRAMPP.app'in KENDİSİ olduğundan FileHelper.errorLogger hâlâ
        // canlı konsola bağlıdır: bu testin BEKLENEN başarısızlığı, kullanıcının açık
        // uygulamasında gerçek bir hata gibi "Taşınamadı: …/hy-move2-…" satırı olarak
        // görünüyordu. Beklenen hata konsolu kirletmesin.
        let savedLogger = FileHelper.errorLogger
        FileHelper.errorLogger = nil
        defer { FileHelper.errorLogger = savedLogger; FileHelper.remove(base) }
        FileHelper.createDirectory(a); FileHelper.write("A", to: "\(a)/f")
        FileHelper.createDirectory(b); FileHelper.write("B", to: "\(b)/f")
        // Hedef zaten var → move başarısız olmalı, kaynak yerinde kalmalı
        XCTAssertFalse(FileHelper.move(from: a, to: b))
        XCTAssertTrue(FileHelper.exists(a), "başarısız move'da kaynak korunmalı")
        XCTAssertEqual(FileHelper.readString("\(b)/f"), "B", "hedef değişmemeli")
    }

    // MARK: - Shell.streamBash zaman aşımı / asılı kalmama

    /// Hiç bitmeyen bir komut (kullanıcı build komutuna `npm run dev` yazarsa) timeout ile
    /// durdurulmalı; eskiden waitUntilExit süresiz bloklayıp çağıran task'ı asardı.
    func testStreamBash_TimeoutTerminatesHangingCommand() async {
        let start = Date()
        let r = await Shell.streamBash("sleep 30", timeout: 2) { _ in }
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 15, "timeout uygulanmadı — çağrı asılı kaldı")
        XCTAssertEqual(r.exitCode, -998, "zaman aşımı exit kodu bekleniyordu")
        XCTAssertTrue(r.isTimeout, "Result.isTimeout true olmalı")
        XCTAssertFalse(r.isSuccess)
    }

    /// bash ÇIKSA bile arka planda kalan bir alt süreç stdout'u açık tutabilir; o durumda
    /// pipe'lar EOF vermez. Sınırsız group.wait() burada sonsuza kadar beklerdi.
    func testStreamBash_BackgroundChildHoldingStdoutDoesNotHang() async {
        let start = Date()
        // Alt kabuk arka planda uyur ve stdout'u miras alır → bash bitse de EOF gelmez
        _ = await Shell.streamBash("(sleep 30 &) ; echo bitti", timeout: 20) { _ in }
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 15, "EOF gelmeyince sınırsız beklendi — çağrı asılı kaldı")
    }

    /// Normal (hızlı biten) komutlar timeout eklendikten sonra da aynen çalışmalı.
    func testStreamBash_NormalCommandStillWorks() async {
        var lines: [String] = []
        let r = await Shell.streamBash("echo merhaba", timeout: 30) { lines.append($0) }
        XCTAssertEqual(r.exitCode, 0)
        XCTAssertTrue(r.output.contains("merhaba"), "çıktı: \(r.output)")
    }

    // MARK: - Boyut metni

    /// Geçersiz değer sessizce başka bir sınıra DÖNÜŞMEZ: form uyarır, dosyaya yazılmaz.
    /// Birimi unutulmuş "512" de geçersizdir: 512 bayt sayılsaydı site hiçbir şey yükleyemezdi.
    func testBytes_ReadsUnitsAndRejectsTheRest() {
        for (text, bytes) in [("10m", 10 << 20), ("100M", 100 << 20), ("1g", 1 << 30), ("512k", 512 << 10), ("1048576", 1 << 20), ("0", 0),
                              ("  10 M  ", 10 << 20), ("512 MB", 512 << 20), ("1024g", 1 << 40)] {
            XCTAssertEqual(Domain.bytes(text), bytes, text)
        }
        for text in ["", "512", "2048", "abc", "-5m", "1.5g", "10mm", "1t", "b", "1025g", "9999999999g", "\(Int.max)k", "99999999999999999999", "٣m", "10m;\n}"] {
            XCTAssertNil(Domain.bytes(text), text)
        }
    }

    // MARK: - Alan adı ayarları

    /// Bütün ayarları varsayılandan FARKLI kayıt: `CodingKeys` ya da okuma satırı unutulan alan her açılışta sıfırlanırdı.
    private func customised(_ d: Domain) -> Domain {
        var d = d
        d.http2Enabled = true; d.noBrowserCache = true; d.listsDirectories = false; d.redirectHTTPToHTTPS = false
        d.maxBodySize = "64M"; d.phpMemoryLimit = "300M"; d.phpMaxTime = 120; d.phpShowErrors = false
        return d
    }

    func testDomainSettings_SurviveSavingAndOneBadValue() throws {
        let d = customised(.php(name: "magaza.test"))
        let data = try JSONEncoder().encode(DomainList(domains: [d]))
        XCTAssertEqual(try JSONDecoder().decode(DomainList.self, from: data).domains, [d])

        let broken = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"phpMaxTime\":120", with: "\"phpMaxTime\":\"çok\"")
        let list = try JSONDecoder().decode(DomainList.self, from: Data(broken.utf8))
        XCTAssertEqual(list.droppedCount, 0, "bozuk tek değer kaydı düşürmemeli")
        XCTAssertNil(list.domains.first?.phpMaxTime)
        XCTAssertEqual(list.domains.first?.phpMemoryLimit, "300M")
    }

    private var everyKind: [Domain] {
        [WebServer.apache, .nginx].flatMap { server in
            [Domain.php(name: "php.test", webServer: server), .nodejs(name: "node.test", port: 3001, webServer: server),
             .staticSite(name: "statik.test", webServer: server)]
        }
    }

    /// İçerik sunan bloklar: `<VirtualHost …>` ya da `server {` ile başlar.
    private func blocks(_ config: String, _ server: WebServer) -> (http: String, https: String) {
        let parts = config.components(separatedBy: server == .apache ? "<VirtualHost" : "\nserver {")
        return (parts[1], parts[2])
    }

    /// HTTP/2 bütün sitelerde ve iki sunucuda, yalnızca https bloğunda; kapalıyken hiç yazılmaz.
    func testHTTP2_IsWrittenOnlyInTheHTTPSBlock() {
        for var d in everyKind {
            d.redirectHTTPToHTTPS = false
            let line = d.webServer == .apache ? "Protocols h2 http/1.1" : "http2           on;"
            XCTAssertFalse(VHostTemplates.generate(for: d).contains(line), d.name)
            d.http2Enabled = true
            let b = blocks(VHostTemplates.generate(for: d), d.webServer)
            XCTAssertFalse(b.http.contains(line), "\(d.webServer) \(d.name)")
            XCTAssertTrue(b.https.contains(line), "\(d.webServer) \(d.name)")
        }
    }

    /// Bir ayar http bloğuna yazılıp https'e yazılmazsa (ya da tersi) site iki adreste farklı davranır.
    func testSiteSettings_ReachBothBlocks() {
        for d in everyKind.map(customised) {
            let config = VHostTemplates.generate(for: d), b = blocks(config, d.webServer)
            var expected = [d.webServer == .apache ? "Header always set Cache-Control \"no-store\"" : "add_header Cache-Control \"no-store\" always;"]
            if d.webServer == .apache, d.platform != .nodejs { expected.append("Options -Indexes") }
            if d.platform == .nodejs { expected.append(d.webServer == .apache ? "-gt 67108864" : "client_max_body_size 67108864;") }
            if d.platform == .php { expected.append(PHPSitePools.socket(for: d)!) }
            for text in expected {
                XCTAssertTrue(b.http.contains(text), "\(d.webServer) \(d.name) http: \(text)")
                XCTAssertTrue(b.https.contains(text), "\(d.webServer) \(d.name) https: \(text)")
            }
            XCTAssertFalse(config.contains("LimitRequestBody"), "Apache bunu PHP'de ve vekilde yok sayar")
        }
        for d in everyKind {
            let config = VHostTemplates.generate(for: d)
            XCTAssertFalse(config.contains("no-store") || config.contains("Options -Indexes") || config.contains("brampp-"), "ayarsız site: \(d.name)")
        }
    }

    /// Nginx ilk eşleşen düzenli ifadeyi kullanır: gizli dosya kuralı sonra gelirse `/.git/x.php` çalışır.
    /// Ters vekilde kural dar kalır, `/node_modules/.vite/` gibi yolları geliştirme sunucuları kullanır. Apache'nin iki
    /// kuralı da ortak dosyadadır: siteyi yeniden kaydetmeden geçerli olurlar. macOS'ta `/.ENV` de aynı dosyadır.
    func testHiddenFiles_AreClosedOnEveryKindOfSite() throws {
        XCTAssertTrue(VHostTemplates.apacheRules.contains(#"RedirectMatch 404 "/\.(?!(well-known|tmb)(/|$))""#))
        XCTAssertTrue(VHostTemplates.apacheRules.contains(#"<LocationMatch "(?i)/\.(env(\.[^/]*)?|git|svn|hg)(/|$)">"#))
        for d in everyKind where d.webServer == .nginx {
            let config = VHostTemplates.generate(for: d)
            let rule = d.platform == .nodejs ? #"location ~* /\.(env(\.[^/]*)?|git|svn|hg)(/|$) { return 404; }"#
                                             : #"location ~ /\.(?!(?:well-known|tmb)(?:/|$)) { return 404; }"#
            let at = try XCTUnwrap(config.range(of: rule), d.name)
            if let php = config.range(of: #"location ~ \.php$"#) { XCTAssertLessThan(at.lowerBound, php.lowerBound) }
        }
    }

    // MARK: - Siteye özel PHP havuzu

    func testPHPPool_ExistsOnlyForSitesWithTheirOwnSettings() throws {
        let plain = Domain.php(name: "magaza.test")
        XCTAssertNil(PHPSitePools.config(for: plain))
        XCTAssertTrue(VHostTemplates.generate(for: plain).contains("proxy:fcgi://127.0.0.1:\(PHPVersion.standard.port)"))

        let own = customised(plain), pool = try XCTUnwrap(PHPSitePools.config(for: own))
        for line in ["php_admin_value[upload_max_filesize] = 67108864", "php_value[memory_limit] = 314572800",
                     "php_value[max_execution_time] = 120", "php_flag[display_errors] = off", "pm = ondemand"] {
            XCTAssertTrue(pool.contains(line), line)
        }
        XCTAssertTrue(pool.contains("post_max_size] = 83886080"), "eşit olsaydı tam sınırdaki dosya reddedilirdi")
        let high = try XCTUnwrap(PHPSitePools.config(for: own, iniPostMax: 256 << 20)), free = try XCTUnwrap(PHPSitePools.config(for: own, iniPostMax: 0))
        XCTAssertTrue(high.contains("post_max_size] = 268435456"), "site sınırı php.ini'dekini düşürmemeli")
        XCTAssertFalse(free.contains("post_max_size"), "php.ini'de sınırsız")
        XCTAssertLessThan(try XCTUnwrap(PHPSitePools.socket(for: own)).utf8.count, 104, "uzun soket yolu sessizce kırpılır")

        var node = Domain.nodejs(name: "node.test", port: 3001); node.maxBodySize = "10m"
        XCTAssertNil(PHPSitePools.socket(for: node))
        var unlimited = plain; unlimited.phpMemoryLimit = "0"
        XCTAssertTrue(try XCTUnwrap(PHPSitePools.config(for: unlimited)).contains("memory_limit] = -1"))
    }

    /// Yeniden adlandırılan sitenin havuzu yer değiştirmemeli; iki PHP sürümü aynı soketi açamaz.
    func testPHPPool_SocketFollowsTheRecordAndTheVersion() {
        var d = customised(.php(name: "eski.test", version: .v83)); let before = PHPSitePools.socket(for: d)
        d.name = "yeni.test"; XCTAssertEqual(PHPSitePools.socket(for: d), before)
        d.phpVersion = .v85; XCTAssertNotEqual(PHPSitePools.socket(for: d), before)
    }

    /// Havuz, web sunucusu eski ayarla çalışırken silinirse site 503 verir: hangi sokete bakıldığı dosyalardan okunur.
    func testPHPPool_SocketsAreReadFromSiteFiles() throws {
        let folder = NSTemporaryDirectory() + "hy_vhost_\(UUID().uuidString)"
        FileHelper.createDirectory(folder); defer { FileHelper.remove(folder) }
        let own = customised(.php(name: "magaza.test")), socket = try XCTUnwrap(PHPSitePools.socket(for: own))
        XCTAssertTrue(FileHelper.write(VHostTemplates.generate(for: own), to: folder + "/magaza.test.conf"))
        XCTAssertTrue(FileHelper.write(VHostTemplates.generate(for: .php(name: "ayarsiz.test")), to: folder + "/ayarsiz.test.conf"))
        XCTAssertTrue(FileHelper.write(socket, to: folder + "/not.txt"))
        XCTAssertEqual(PHPSitePools.sockets(in: folder), [(socket as NSString).lastPathComponent])
    }

    // MARK: - php.ini

    /// PHP son tanımı kullanır, tırnağı ve satır sonundaki açıklamayı saymaz. İlkini okumak da değiştirmek de yanlıştır.
    func testPHPIni_IsReadAndWrittenTheWayPHPReadsIt() {
        for (text, value) in [("post_max_size = 8M", "8M"), ("post_max_size=512M ; büyük formlar", "512M"), ("  post_max_size = \"512M\"", "512M"), ("post_max_size = 8M\npost_max_size = 512M\n", "512M"),
                              ("post_max_size = 8M\r\nmemory_limit = 1G\r\n", "8M"), ("; post_max_size = 8M", nil), ("post_max_size =", nil), ("post_max_size_x = 8M", nil)] as [(String, String?)] {
            XCTAssertEqual(PHPExtensionManager.iniValue("post_max_size", in: text), value, text)
        }
        for (text, result) in [("a = 1\npost_max_size = 8M ; not\nb = 2", "a = 1\npost_max_size = 64M\nb = 2"), ("post_max_size = 8M\npost_max_size = 9M", "post_max_size = 8M\npost_max_size = 64M"),
                               ("a = 1\n\n;post_max_size = 8M\nb = 2", "a = 1\n\npost_max_size = 64M\nb = 2"), ("a = 1", "a = 1\npost_max_size = 64M")] {
            XCTAssertEqual(PHPExtensionManager.setting("post_max_size", to: "64M", in: text), result, text)
        }
    }

    // MARK: - Aynı siteye iki ayar

    /// İkisi de aynı eski kayıttan kurulur; ikincinin tamamı yazılsaydı birincisi sessizce kaybolurdu.
    func testDomainEdits_WriteOnlyTheFieldsTheyChanged() {
        var start = Domain.php(name: "magaza.test"); start.maxBodySize = "64M"; start.isRunning = true
        var a = start; a.phpMemoryLimit = "300M"; a.maxBodySize = nil
        var b = start; b.noBrowserCache = true; b.phpVersion = .v84; b.serviceDependencies = ["mariadb"]
        let both = b.applyingChanges(since: start, to: a.applyingChanges(since: start, to: start))
        XCTAssertEqual([both.phpMemoryLimit, both.maxBodySize, both.phpVersion?.rawValue], ["300M", nil, "8.4"], "boşaltılan alan da değişikliktir")
        XCTAssertTrue(both.noBrowserCache && both.isRunning); XCTAssertEqual(both.serviceDependencies, ["mariadb"])
        XCTAssertEqual(start.applyingChanges(since: start, to: both), both, "değişmeyen kayıt hiçbir şeyi geri almaz")
        XCTAssertEqual(both.createdAt, start.createdAt)
    }

    // MARK: - Eski site dosyaları

    /// 2.07'nin yazdığı dosya tanınmalı: ayar penceresi o sitede değişiklik olmadan da Kaydet'i açar.
    func testVHost_FilesWrittenByOlderVersionsAreRecognised() {
        XCTAssertTrue(VHostTemplates.isOutdated("    RequestHeader set X-Forwarded-Host \"vekil.test\"", .apache))
        XCTAssertTrue(VHostTemplates.isOutdated("    LimitRequestBody 10485760", .apache))
        XCTAssertTrue(VHostTemplates.isOutdated("server { listen 8080; location / { try_files $uri =404; } }", .nginx))
        for d in everyKind { XCTAssertFalse(VHostTemplates.isOutdated(VHostTemplates.generate(for: d), d.webServer), "\(d.webServer) \(d.name)") }
    }

    // MARK: - Apache HTTP/2 kipi

    /// İki kip birden etkin olursa Apache başlamaz: sonuçta tam bir etkin kip satırı kalmalı.
    func testApacheConf_SwitchesToEventInOneStep() {
        let stock = """
        Listen 80
        #LoadModule mpm_event_module lib/httpd/modules/mod_mpm_event.so
        LoadModule mpm_prefork_module lib/httpd/modules/mod_mpm_prefork.so
        #LoadModule mpm_worker_module lib/httpd/modules/mod_mpm_worker.so
        #LoadModule http2_module lib/httpd/modules/mod_http2.so
        """
        func active(_ conf: String) -> [String] {
            conf.components(separatedBy: "\n").filter { $0.hasPrefix("LoadModule") }.map { $0.components(separatedBy: " ")[1] }
        }
        XCTAssertFalse(ApacheConf.servesHTTP2(stock))
        let done = ApacheConf.enablingHTTP2(stock)
        XCTAssertEqual(active(done), ["mpm_event_module", "http2_module"])
        XCTAssertTrue(ApacheConf.servesHTTP2(done))
        XCTAssertEqual(ApacheConf.enablingHTTP2(done), done)

        // Satırı hiç olmayan dosyada eklenir; `worker` seçmiş kullanıcının kipine dokunulmaz.
        XCTAssertEqual(active(ApacheConf.enablingHTTP2("LoadModule mpm_prefork_module x.so")), ["http2_module", "mpm_event_module"])
        XCTAssertEqual(active(ApacheConf.enablingHTTP2("LoadModule mpm_worker_module x.so")), ["http2_module", "mpm_worker_module"])
    }

    // MARK: - Paylaşım parolası

    /// `AuthMerging And` düşerse bu kural phpMyAdmin'in "yalnızca bu Mac" kuralının YERİNE geçer: parolayı bilen
    /// ziyaretçi phpMyAdmin'e girer. `Satisfy All` düşerse eski bir .htaccess parolayı kaldırır.
    func testShareRules_KeepPhpMyAdminClosedAndHideThePassword() {
        let rules = [Domain.php(name: "magaza.test"), .nodejs(name: "node.test", port: 3001)].map { ShareRule(domain: $0, user: "misafir", password: "gizli-88") }
        let apache = VHostTemplates.shareRules(.apache, rules)
        XCTAssertEqual(apache.components(separatedBy: "AuthMerging And").count, 3)
        XCTAssertEqual(apache.components(separatedBy: "Satisfy All").count, 3)
        XCTAssertEqual(apache.components(separatedBy: "RequestHeader unset Authorization").count, 2, "PHP sitesinde parolayı da silerdi")
        for line in ["ErrorDocument 401 default", "ErrorDocument 403 default"] { XCTAssertEqual(apache.components(separatedBy: line).count, 3, ".htaccess'teki hata sayfası içeriği sızdırırdı") }
        XCTAssertEqual(apache.components(separatedBy: "<Location \"/\">\n<If ").count, 3, ".htaccess'teki <If>, sunucudaki <If>den sonra işlenir")
        XCTAssertEqual(apache.components(separatedBy: "<Directory ").count, 3, "PHP sitesinde parola dosyası site klasörüne ve klasör dışındaki Alias'lara bağlıdır, vekilde klasör yoktur")
        XCTAssertFalse(apache.contains("<Proxy"), "Require'ı olmayan bütün ters vekil siteleri 500 verirdi")
        XCTAssertTrue(apache.contains(#"m#^magaza\.test\.?(:[0-9]+)?$#i"#))
        for text in [apache, VHostTemplates.shareRules(.nginx, rules)] { XCTAssertFalse(text.contains("gizli-88")) }

        XCTAssertTrue(ShareRule.isValid(ShareRule.randomPassword()))
        for bad in ["", "abc", "boş luk", "parolaş", "satır\nsonu", String(repeating: "x", count: 65)] { XCTAssertFalse(ShareRule.isValid(bad), bad) }
    }

    /// `ad:soyad` adı ikiye böler, `#` ile başlayan satırı sunucu yorum sayar: ikisinde de doğru parola reddedilirdi.
    func testShareRule_UserNameSurvivesThePasswordFile() {
        for good in ["misafir", "guest", "a", "Magaza-2026", "ayse@ornek.test", String(repeating: "x", count: 64)] { XCTAssertTrue(ShareRule.isValidUser(good), good) }
        for bad in ["", "iki kelime", "ayşe", "ad:soyad", "#ad", "satır\nsonu", String(repeating: "x", count: 65)] { XCTAssertFalse(ShareRule.isValidUser(bad), bad) }
    }

    /// Apache parola dosyasını klasöre bağlar: ikinci paylaşım açılsaydı birincinin ziyaretçisi doğru parolayla da giremezdi.
    func testShareRule_SameApacheFolderNeedsTheSameLogin() {
        func rule(_ site: Domain, _ folder: String, user: String, password: String = "gizli-88") -> ShareRule {
            var site = site
            site.customDocumentRoot = folder
            return ShareRule(domain: site, user: user, password: password)
        }
        let shop = rule(.php(name: "magaza.test"), "/site", user: "ayse"), demo = Domain.php(name: "demo.magaza.test")
        for folder in ["/site/", "/./site", "/baska/../site"] { XCTAssertTrue(shop.clashes(with: rule(demo, folder, user: "veli")), folder) }
        XCTAssertTrue(shop.clashes(with: rule(demo, "/site", user: "ayse", password: "baska-99")), "en olağanı: ad öntanımlı, yalnız parola farklı")
        XCTAssertFalse(shop.clashes(with: rule(shop.domain, "/site", user: "veli")), "site kendisiyle çakışmaz")
        XCTAssertFalse(shop.clashes(with: rule(demo, "/site", user: "ayse")), "aynı bilgilerle ikisi de açılır")
        for folder in ["/site/demo", "/site2"] { XCTAssertFalse(shop.clashes(with: rule(demo, folder, user: "veli")), folder) }
        for site in [Domain.php(name: "nginx.test", webServer: .nginx), .nodejs(name: "node.test", port: 3001, webServer: .apache)] {
            XCTAssertFalse(shop.clashes(with: rule(site, "/site", user: "veli")), site.name)
        }
    }

    /// Yok sayılan bir ad ya da parola, isteyen siteyi parolalı sanırken herkese açardı.
    func testMCPStartShare_NeverIgnoresALogin() {
        let bad: [[String: Any]] = [["username": "ayse"], ["username": "a:b", "password": "gizli-88"], ["password": "abc"],
                                    ["port": 5173, "username": "ayse"], ["port": 5173, "password": "gizli-88"],
                                    ["name": "magaza.test", "pass": "gizli-88"], ["name": "magaza.test", "Password": "gizli-88"],
                                    ["name": "magaza.test", "minutes": 0], ["port": 5173, "minutes": 1441], ["name": "magaza.test", "minute": 60]]
        for a in bad { XCTAssertNotNil(MCPServer.shareMistake(a), "\(a)") }
        let good: [[String: Any]] = [["name": "magaza.test"], ["port": 5173], ["name": "magaza.test", "password": "gizli-88"],
                                     ["name": "magaza.test", "username": "ayse", "password": "gizli-88"], ["port": 5173, "minutes": 60]]
        for a in good { XCTAssertNil(MCPServer.shareMistake(a), "\(a)") }
    }

    // MARK: - MCP: site ayarları

    func testMCPSiteSettings_ApplyAndClear() {
        var d = Domain.php(name: "magaza.test"), changes: [String] = []
        XCTAssertNil(MCPServer.applySiteSettings(["http2": true, "max_request_size": "100M", "memory_limit": "512M", "max_execution_time": 300,
                                                  "display_errors": "on", "browser_cache": false, "directory_listing": false], to: &d, changes: &changes))
        XCTAssertEqual([d.maxBodySize, d.phpMemoryLimit], ["100M", "512M"])
        XCTAssertEqual([d.http2Enabled, d.noBrowserCache, !d.listsDirectories, d.phpShowErrors == true, d.phpMaxTime == 300], Array(repeating: true, count: 5))
        XCTAssertEqual(changes.count, 7)
        XCTAssertNil(MCPServer.applySiteSettings(["max_request_size": "", "memory_limit": "", "max_execution_time": -1, "display_errors": "default"], to: &d, changes: &changes))
        XCTAssertFalse(d.hasPHPSettings)
    }

    func testMCPSiteSettings_RejectWhatTheFormRejects() {
        var plain = Domain.php(name: "magaza.test"); plain.sslEnabled = false
        for (arguments, d) in [(["http2": true], plain), (["redirect_to_https": true], plain), (["max_request_size": "çok"], plain), (["max_request_size": "0"], plain), (["max_request_size": "100"], plain),
                               (["memory_limit": "1M\nauto_prepend_file=/x"], plain), (["max_execution_time": 3601], plain), (["display_errors": "belki"], plain),
                               (["memory_limit": "1G"], .nodejs(name: "node.test", port: 3001)), (["directory_listing": false], .nodejs(name: "node.test", port: 3001)),
                               (["max_request_size": "1G"], .staticSite(name: "statik.test"))] as [([String: Any], Domain)] {
            var d = d, changes: [String] = []; let before = d
            XCTAssertNotNil(MCPServer.applySiteSettings(arguments, to: &d, changes: &changes), "\(arguments)")
            XCTAssertEqual(d, before); XCTAssertTrue(changes.isEmpty)
        }
    }

    // MARK: - FileHelper kodlama koruması

    /// İkili dosya "okundu" sayılıp UTF-8 olarak geri yazılırsa KALICI bozulur.
    /// Latin-1 tüm baytları eşlediğinden bu koruma eskiden hiç çalışmıyordu.
    func testReadStringDetailed_BinaryIsUnreadable() {
        let path = NSTemporaryDirectory() + "hy_bin_\(UUID().uuidString)"
        let binary = Data([0x00, 0x01, 0x02, 0xFF, 0xFE, 0x00])
        XCTAssertTrue(FileHelper.write(binary, to: path))
        defer { FileHelper.remove(path) }

        if case .unreadable = FileHelper.readStringDetailed(path) {
            // beklenen
        } else {
            XCTFail("NUL içeren ikili dosya .unreadable dönmeliydi")
        }
        XCTAssertNil(FileHelper.readString(path))
    }

    /// Latin-1 bir config düzenlendiğinde UTF-8'e çevrilmemeli (baytlar değişir).
    func testAppendLineIfMissing_PreservesLatin1Encoding() {
        let path = NSTemporaryDirectory() + "hy_l1_\(UUID().uuidString)"
        // "Görünüm" Latin-1'de tek baytlı; UTF-8'de çok baytlı olurdu
        let original = "# Ayarlar: Görünüm\nListen 80\n"
        guard let l1 = original.data(using: .isoLatin1) else { return XCTFail("Latin-1 kodlanamadı") }
        XCTAssertTrue(FileHelper.write(l1, to: path))
        defer { FileHelper.remove(path) }

        // Latin-1 olarak algılanmalı
        guard case .ok(_, let enc) = FileHelper.readStringDetailed(path) else {
            return XCTFail("okunamadı")
        }
        XCTAssertEqual(enc, .isoLatin1)

        XCTAssertTrue(FileHelper.appendLineIfMissing("Listen 8080", to: path))

        // Dosya HÂLÂ Latin-1 olmalı (UTF-8 olarak çözülememeli) ve içerik korunmalı
        let after = FileHelper.readData(path)!
        XCTAssertNil(String(data: after, encoding: .utf8), "dosya UTF-8'e çevrilmiş — baytlar bozuldu")
        let text = String(data: after, encoding: .isoLatin1)!
        XCTAssertTrue(text.contains("Görünüm"), "özgün Türkçe karakterler korunmalı")
        XCTAssertTrue(text.contains("Listen 8080"), "yeni satır eklenmeli")
    }

    // MARK: - MCPToolsSkill

    /// Uygulamanın gömdüğü beceri metni ile depodaki SKILL.md ayrışmamalı: kurulan beceri
    /// (ve Codex AGENTS.md bölümü) bu sabitten yazılır, depodaki dosya ise geliştiricinin
    /// gördüğü kaynaktır. Biri güncellenip diğeri unutulursa bu test kırılır.
    func testMCPToolsSkill_MatchesRepositorySkillFile() throws {
        // #filePath: <depo>/macos/BRAMPPTests/BRAMPPTests.swift → iki üst klasör depo kökü
        let testDir  = (#filePath as NSString).deletingLastPathComponent      // …/BRAMPPTests
        let repoRoot = ((testDir as NSString).deletingLastPathComponent       // …/macos
                        as NSString).deletingLastPathComponent                // depo kökü
        let path = repoRoot + "/.claude/skills/\(MCPToolsSkill.name)/SKILL.md"

        // CI'da yalnızca derlenmiş ürün olabilir; kaynak ağacı yoksa testi atla.
        guard let fileText = FileHelper.readString(path) else {
            throw XCTSkip("Depodaki beceri dosyası okunamadı: \(path)")
        }
        // Karşılaştırma ŞABLON üzerinden yapılır: depo dosyası da `{{PORT}}` yer tutucusunu
        // taşıyorsa doğrudan; hâlâ somut varsayılan portu içeriyorsa ikame edilmiş metinle
        // (böylece iki dosya ancak yer tutucu dışında bir fark varsa kırılır).
        let expected = fileText.contains(MCPToolsSkill.portPlaceholder)
            ? MCPToolsSkill.markdown
            : MCPToolsSkill.rendered(port: MCPToolsSkill.defaultPort)
        XCTAssertEqual(expected, fileText,
                       "MCPToolsSkill.markdown ile \(path) ayrışmış")
    }

    /// Veritabanı becerisi için aynı senkron güvencesi — metin Swift'te, kopya depoda.
    func testMySQLSkill_MatchesRepositorySkillFile() throws {
        let testDir  = (#filePath as NSString).deletingLastPathComponent
        let repoRoot = ((testDir as NSString).deletingLastPathComponent
                        as NSString).deletingLastPathComponent
        let path = repoRoot + "/.claude/skills/\(BramppMySQLSkill.name)/SKILL.md"

        guard let fileText = FileHelper.readString(path) else {
            throw XCTSkip("Depodaki beceri dosyası okunamadı: \(path)")
        }
        let expected = fileText.contains(BramppMySQLSkill.portPlaceholder)
            ? BramppMySQLSkill.markdown
            : BramppMySQLSkill.rendered(port: BramppMySQLSkill.defaultPort)
        XCTAssertEqual(expected, fileText,
                       "BramppMySQLSkill.markdown ile \(path) ayrışmış")
    }

    /// Veritabanı becerisi de portu sabit yazmamalı.
    func testMySQLSkill_PortPlaceholderIsSubstituted() {
        XCTAssertTrue(BramppMySQLSkill.markdown.contains(BramppMySQLSkill.portPlaceholder),
                      "şablonda {{PORT}} yer tutucusu olmalı")
        let rendered = BramppMySQLSkill.rendered(port: 9123)
        XCTAssertFalse(rendered.contains(BramppMySQLSkill.portPlaceholder))
        XCTAssertTrue(rendered.contains("http://127.0.0.1:9123/mcp"))
    }

    /// İki beceri AYRI klasörlere kurulmalı — aynı yola yazılırsa biri diğerini ezer.
    /// Her katalog anahtarının iki dilinde de AYNI biçim belirteçleri olmalı.
    ///
    /// `String(format:)` fazla argümanı sessizce yutar, eksik argümanda çöp gösterir.
    /// TR metninde `%@` olup EN metninde olmaması bu yüzden hata vermez — yalnızca
    /// yanlış metin üretir ve fark edilmez. Belirteçler kümesi eşitlenerek yakalanır.
    func testCatalog_FormatSpecifiersMatchAcrossLanguages() {
        let pattern = try! NSRegularExpression(pattern: "%(?:\\d+\\$)?[@dfs]")
        func specs(_ s: String) -> [String] {
            let r = NSRange(s.startIndex..., in: s)
            return pattern.matches(in: s, range: r)
                .compactMap { Range($0.range, in: s).map { String(s[$0]) } }
                .sorted()
        }
        for (key, langs) in L10n.catalog where langs.count > 1 {
            let byLang = langs.mapValues(specs)
            let reference = byLang.first!.value
            for (lang, found) in byLang {
                XCTAssertEqual(found, reference,
                               "\(key): \(lang) belirteçleri diğer dillerle uyuşmuyor — \(byLang)")
            }
        }
    }

    /// **KATALOGDA OLMAYAN LOG ANAHTARI HAM HÂLİYLE YAZILIR.**
    ///
    /// `L10n.logText` anahtarı bulamazsa anahtarın KENDİSİNİ döndürür; Debug'da bu göze
    /// çarpmaz çünkü konsola bakan biri olmayabilir, Release'de ise kullanıcı
    /// "log.svc.portsRolledBack" satırını görür. Bu üçü tam olarak öyleydi:
    /// çağrılıyorlardı, hiçbir katalogda yoktular.
    func testLogCatalog_ServiceKeysReferencedByServiceManagerExist() {
        let keys = ["log.svc.quitStoppingDomains",
                    "log.svc.apacheVhostPortsUpdated",
                    "log.svc.portsRolledBack"]
        for key in keys {
            guard let entry = L10n.logEntry(for: key) else {
                XCTFail("\(key) hiçbir log katalogunda yok — Release'de ham anahtar yazılır")
                continue
            }
            for lang in ["tr", "en"] {
                XCTAssertFalse((entry[lang] ?? "").isEmpty, "\(key) için \(lang) çevirisi boş")
            }
            // Anahtarın katalogda bulunması yetmez: çözüm gerçekten METİN döndürmeli.
            // (Release'de eksik anahtar `key`in kendisi, Debug'da `⟨key⟩` olarak döner.)
            let rendered = L10n.renderLog(key: key, args: ["3", "4"])
            XCTAssertNotEqual(rendered, key)
            XCTAssertNotEqual(rendered, "⟨\(key)⟩")
        }
        // Argümanlı iki anahtar sayıyı gerçekten yerleştirmeli — `%@`si düşmüş bir
        // metin "Apache vhost portları güncellendi ( dosya)" üretirdi.
        for key in ["log.svc.quitStoppingDomains", "log.svc.apacheVhostPortsUpdated"] {
            for lang in ["tr", "en"] {
                XCTAssertTrue((L10n.logEntry(for: key)?[lang] ?? "").contains("%@"),
                              "\(key) (\(lang)) sayıyı yerleştirecek belirteci taşımalı")
            }
        }
    }

    /// Uyarı metinleri Swift içinde SABİT yazılmamalı.
    ///
    /// DomainManager'daki sekiz uyarı sabit Türkçeydi; İngilizce arayüzde de Türkçe
    /// görünüyorlardı. Anahtarların varlığı ve iki dilde dolu olması burada güvenceye alınır.
    func testDomainAlerts_AreLocalizedInBothLanguages() {
        let keys = ["dom.alert.invalidName.title", "dom.alert.invalidName.msg",
                    "dom.alert.reservedName.title", "dom.alert.reservedName.msg",
                    "dom.alert.duplicateName.title", "dom.alert.duplicateName.msg",
                    "dom.alert.dotnetMissing.title", "dom.alert.dotnetMissing.msg",
                    "dom.health.ok.title", "dom.health.ok.msg",
                    "dom.health.unreachable.title", "dom.health.unreachable.msg",
                    "dom.health.backendDown.title", "dom.health.backendDown.msg",
                    "dom.health.unexpected.title", "dom.health.unexpected.msg"]
        for key in keys {
            guard let entry = L10n.catalog[key] else {
                XCTFail("\(key) katalogda yok"); continue
            }
            for lang in ["tr", "en"] {
                let text = entry[lang] ?? ""
                XCTAssertFalse(text.isEmpty, "\(key) için \(lang) çevirisi boş")
            }
            // "TR ile EN aynı olmamalı" diye bir kural YOK: "⚠️ %1$@ — HTTP %2$@" gibi
            // yalnızca yer tutucu ve protokol adı içeren başlıklar iki dilde de aynıdır.
            // Gerçek invariantlar burada anahtarın varlığı ve dolu olması; biçim
            // belirteçlerinin tutarlılığını testCatalog_FormatSpecifiers… güvenceye alır.
        }
    }

    /// Örneklerde `.test` önerilmeli, `.local` DEĞİL.
    ///
    /// `.local` mDNS'e ayrılmıştır (RFC 6762) ve macOS'ta çözümleme gecikmesi yaratır.
    /// Yerel HTTPS rehberimiz bunu zaten anlatıyordu, ama uygulama ve beceri metinleri
    /// hâlâ `.local` dağıtıyordu — kendi tavsiyemizle çelişen bu durum böyle yakalanır.
    /// Doğrulama TLD'den bağımsızdır; değişen yalnızca ÖNERİ, mevcut alan adları çalışır.
    func testExamples_RecommendTestTLD_NotLocal() {
        let example = L10n.catalog["dom.example"]
        XCTAssertNotNil(example, "dom.example anahtarı olmalı")
        for (lang, text) in example ?? [:] {
            XCTAssertTrue(text.contains(".test"), "\(lang): örnek .test önermeli — \(text)")
            XCTAssertFalse(text.contains(".local"), "\(lang): örnek .local önermemeli — \(text)")
        }

        for (name, markdown) in [("mcptools", MCPToolsSkill.markdown),
                                 ("brampp_mysql", BramppMySQLSkill.markdown)] {
            XCTAssertFalse(markdown.contains(".local"),
                           "\(name) becerisi örnek alan adı olarak .local vermemeli")
            XCTAssertTrue(markdown.contains(".test"), "\(name) becerisi .test örneği içermeli")
        }
    }







    /// Yeni bir servis KATEGORİSİ eklendiğinde kurulu denetimi de eklenmezse servis
    /// hiçbir zaman "kurulu" görünemez. cloudflared tam olarak böyle kaybolmuştu:
    /// `.sharing` kategorisi `getInstalledVersion` içindeki `default: return nil`
    /// dalına düşüyordu. Bu test, kurulu denetimi olan kategorileri kayıt altına alır.
    func testServiceCatalog_RuntimeCategoriesHaveInstallDetection() {
        let runtimeCategories = Set(
            Service.defaultServices.filter { $0.type == .runtime }.map(\.category))
        // getInstalledVersion içinde açıkça ele alınan kategoriler
        let handled: Set<ServiceCategory> = [.nodejs, .python, .dotnet, .sharing]
        let missing = runtimeCategories.subtracting(handled)
        XCTAssertTrue(missing.isEmpty,
                      "bu kategorilerin kurulu denetimi yok, hep 'kurulu değil' görünürler: \(missing)")
    }

    /// Paylaşım servisi kataloğa gerçekten girmiş olmalı.
    func testServiceCatalog_ContainsCloudflaredAsRuntime() {
        guard let cf = Service.defaultServices.first(where: { $0.id == "cloudflared" }) else {
            return XCTFail("cloudflared katalogda yok")
        }
        XCTAssertEqual(cf.type, .runtime, "brew services onu yönetmez — daemon değil")
        XCTAssertEqual(cf.category, .sharing)
        XCTAssertEqual(cf.brewName, "cloudflared")
    }

    // MARK: - Teşhis

    /// "Port kullanımda" demek yetmez — KİMİN kullandığı söylenmeli, çünkü kullanıcının
    /// atacağı adım buna bağlı (durdur / port değiştir).
    func testDiagnostics_NamesTheProcessHoldingThePort() {
        let f = Diagnostics.portConflict(port: 80, expectedProcess: "httpd",
                                         actualProcess: "nginx", actualPID: 4821)
        XCTAssertEqual(f.level, .fail)
        XCTAssertTrue(f.detail.contains("nginx"), "çakışan sürecin adı görünmeli")
        XCTAssertTrue(f.detail.contains("4821"), "PID görünmeli")
        XCTAssertNotNil(f.remedy, "sorunlu bulguda ne yapılacağı yazmalı")
    }

    /// `lsof` komut adını tam yolla verebilir; son bileşene bakılmazsa kendi
    /// sürecimizi yabancı sanardık.
    func testDiagnostics_MatchesOwnProcessByBasename() {
        let f = Diagnostics.portConflict(port: 8080, expectedProcess: "nginx",
                                         actualProcess: "/opt/homebrew/bin/nginx", actualPID: 12)
        XCTAssertEqual(f.level, .pass)
        XCTAssertNil(f.remedy)
    }

    func testDiagnostics_FreePortIsNotAProblem() {
        let f = Diagnostics.portConflict(port: 443, expectedProcess: "httpd",
                                         actualProcess: nil, actualPID: nil)
        XCTAssertEqual(f.level, .pass)
    }

    /// apachectl ve nginx başarıyı FARKLI yazar ve ikisi de uyarıyı stderr'e döker;
    /// yalnızca çıkış koduna bakmak yanıltıcı.
    func testDiagnostics_ReadsBothConfigSuccessPhrasings() {
        XCTAssertEqual(Diagnostics.configVerdict(server: "Apache",
                                                 output: "Syntax OK", exitOK: false).level, .pass)
        XCTAssertEqual(Diagnostics.configVerdict(server: "Nginx",
                                                 output: "configuration file ... syntax is ok",
                                                 exitOK: false).level, .pass)
    }

    /// Apache uyarıyı MODÜL ETİKETİYLE yazar ve "warning" sözcüğü hiç geçmez.
    /// Yalnızca "warning" arandığında gerçek uyarılar "sorun yok" diye raporlanıyordu —
    /// bu çıktı makinedeki gerçek `apachectl configtest` sonucundan alındı.
    func testDiagnostics_DetectsApacheModuleTaggedWarning() {
        let real = """
        [Mon Aug 10 01:24:16.530841 2026] [alias:warn] [pid 34128] AH00671: The Alias \
        directive in /opt/homebrew/etc/httpd/extra/phpmyadmin.conf at line 7 will \
        probably never match because it overlaps an earlier Alias.
        Syntax OK
        """
        let f = Diagnostics.configVerdict(server: "Apache", output: real, exitOK: true)
        XCTAssertEqual(f.level, .warn, "modül etiketli uyarı yakalanmalı")
        XCTAssertNotNil(f.remedy)
        XCTAssertTrue(f.remedy?.contains("AH00671") == true,
                      "zaman damgası ve PID atılıp mesaj gösterilmeli: \(f.remedy ?? "-")")
        XCTAssertFalse(f.remedy?.contains("pid 34128") == true, "PID gürültüsü atılmalı")
    }

    /// Nginx uyarıyı `nginx: [warn]` biçiminde yazar.
    func testDiagnostics_DetectsNginxBracketWarning() {
        let out = """
        nginx: [warn] conflicting server name "x.test" on 0.0.0.0:8080, ignored
        nginx: configuration file /opt/homebrew/etc/nginx/nginx.conf test is successful
        """
        XCTAssertEqual(Diagnostics.configVerdict(server: "Nginx", output: out, exitOK: true).level,
                       .warn)
    }

    /// Uyarı hata değildir: sunucu başlar ama kullanıcı bilmeli.
    func testDiagnostics_WarningIsNotFailure() {
        let warn = Diagnostics.configVerdict(
            server: "Apache",
            output: "Warning: DocumentRoot does not exist\nSyntax OK", exitOK: true)
        XCTAssertEqual(warn.level, .warn)
        XCTAssertNotNil(warn.remedy)

        let bad = Diagnostics.configVerdict(
            server: "Nginx",
            output: "nginx: [emerg] unknown directive \"servr\" in /x.conf:3", exitOK: false)
        XCTAssertEqual(bad.level, .fail)
    }

    /// Sorunlar üste gelmeli; aynı seviyedekiler özgün sırasını korumalı.
    func testDiagnostics_SortsProblemsFirstAndStably() {
        let input = [
            Diagnostics.Finding(id: "a", title: "A", level: .pass, detail: "", remedy: nil),
            Diagnostics.Finding(id: "b", title: "B", level: .fail, detail: "", remedy: nil),
            Diagnostics.Finding(id: "c", title: "C", level: .pass, detail: "", remedy: nil),
            Diagnostics.Finding(id: "d", title: "D", level: .warn, detail: "", remedy: nil),
        ]
        XCTAssertEqual(Diagnostics.sorted(input).map(\.id), ["b", "d", "a", "c"])
        XCTAssertEqual(Diagnostics.summary(input), .fail)
        XCTAssertEqual(Diagnostics.summary([input[0], input[2]]), .pass)
    }

    // MARK: - PHP Profilleyici

    /// Blok eklenip çıkarıldığında kullanıcının php.ini'si BOZULMAMALI.
    /// Bu dosya bozulursa o PHP sürümü hiç çalışmaz.
    func testProfiler_RoundTripLeavesUserContentIntact() {
        let original = """
        [PHP]
        memory_limit = 512M
        upload_max_filesize = 64M

        [xdebug]
        xdebug.client_host = localhost
        """
        let on = PHPProfiler.applying(to: original, alwaysOn: false)
        XCTAssertTrue(PHPProfiler.isEnabled(in: on))
        XCTAssertTrue(on.contains("memory_limit = 512M"), "kullanıcı ayarı korunmalı")
        XCTAssertTrue(on.contains("xdebug.client_host = localhost"),
                      "kullanıcının kendi xdebug ayarına dokunulmamalı")

        let off = PHPProfiler.removing(from: on)
        XCTAssertFalse(PHPProfiler.isEnabled(in: off))
        XCTAssertTrue(off.contains("memory_limit = 512M"))
        XCTAssertTrue(off.contains("xdebug.client_host = localhost"))
        XCTAssertFalse(off.contains("xdebug.output_dir"), "blok tamamen kalkmalı")
    }

    /// İki kez açmak bloğu ÇOĞALTMAMALI — yinelenen yönergeler php.ini'de
    /// öngörülemez davranışa yol açar.
    func testProfiler_EnablingTwiceDoesNotDuplicate() {
        let base = "[PHP]\nmemory_limit = 256M\n"
        let once = PHPProfiler.applying(to: base, alwaysOn: false)
        let twice = PHPProfiler.applying(to: once, alwaysOn: true)
        let marks = twice.components(separatedBy: PHPProfiler.beginMark).count - 1
        XCTAssertEqual(marks, 1, "blok bir kez bulunmalı")
        XCTAssertTrue(PHPProfiler.isAlwaysOn(in: twice), "ikinci çağrı kipi güncellemeli")
    }

    /// VARSAYILAN tetikleyici kipi olmalı: `start_with_request=yes` her isteği
    /// profiller, dakikalar içinde yüzlerce MB üretir ve siteyi yavaşlatır.
    func testProfiler_DefaultsToTriggerNotEveryRequest() {
        let block = PHPProfiler.iniBlock()
        XCTAssertTrue(block.contains("xdebug.start_with_request = trigger"))
        XCTAssertFalse(block.contains("start_with_request = yes"))
        XCTAssertTrue(block.contains("xdebug.mode = profile"))

        let always = PHPProfiler.iniBlock(alwaysOn: true)
        XCTAssertTrue(always.contains("xdebug.start_with_request = yes"))
    }

    /// İşaret yoksa içerik AYNEN dönmeli — profilleyici hiç açılmamış bir
    /// php.ini'yi "temizlemek" onu değiştirmemeli.
    func testProfiler_RemovingFromUntouchedFileChangesNothing() {
        let original = "[PHP]\nmemory_limit = 128M\n"
        XCTAssertEqual(PHPProfiler.removing(from: original), original)
        XCTAssertFalse(PHPProfiler.isEnabled(in: original))
        XCTAssertFalse(PHPProfiler.isAlwaysOn(in: original))
    }

    // MARK: - Log akışı (LogTailer)

    /// Dosya küçüldüyse tutulan okuma konumu geçersizdir.
    ///
    /// `> dosya` ile boşaltma ya da gözetmenin logu yeniden yaratması bu duruma yol açar.
    /// Fark körlemesine hesaplansaydı `UInt64` taşar ve devasa bir okuma denenirdi.
    func testLogTailer_DetectsTruncation() {
        XCTAssertEqual(LogTailer.resolvedOffset(fileSize: 50, currentOffset: 500), 0,
                       "dosya küçüldü — baştan okunmalı")
        XCTAssertEqual(LogTailer.resolvedOffset(fileSize: 500, currentOffset: 500), 500,
                       "değişmemişse konum korunur")
        XCTAssertEqual(LogTailer.resolvedOffset(fileSize: 900, currentOffset: 500), 500,
                       "büyümüşse konumdan devam edilir")
        XCTAssertEqual(LogTailer.resolvedOffset(fileSize: 0, currentOffset: 0), 0)
    }

    /// Sonsuza kadar biriken log pencereyi şişirir; son N satır tutulur.
    func testLogTailer_CapsLineCount() {
        let text = (1...100).map { "satır \($0)" }.joined(separator: "\n")
        let capped = LogTailer.capped(text, maxLines: 10)
        let lines = capped.split(separator: "\n")
        XCTAssertEqual(lines.count, 10)
        XCTAssertEqual(lines.first, "satır 91", "en ESKİ değil en YENİ satırlar kalmalı")
        XCTAssertEqual(lines.last, "satır 100")

        // Tavanın altındaki metin olduğu gibi kalır
        XCTAssertEqual(LogTailer.capped("a\nb", maxLines: 10), "a\nb")
        XCTAssertEqual(LogTailer.capped("a\nb", maxLines: 0), "")
    }

    /// Boş satırlar korunmalı: log çıktısındaki boşluklar okunabilirliğin parçası.
    func testLogTailer_PreservesBlankLines() {
        let text = "bir\n\niki\n\n\nüç"
        XCTAssertEqual(LogTailer.capped(text, maxLines: 100), text)
        XCTAssertEqual(LogTailer.capped(text, maxLines: 3).split(separator: "\n",
                                                                omittingEmptySubsequences: false).count, 3)
    }

    // MARK: - Tünel (Cloudflare Quick Tunnel)

    /// cloudflared adresi bir kutu çiziminin İÇİNDE, satır ortasında yazar.
    /// Satır başı/sonu araması yapılsaydı adres hiç bulunmazdı.
    func testTunnel_ParsesURLFromRealLogOutput() {
        let log = """
        2026-08-09T10:00:00Z INF Thank you for trying Cloudflare Tunnel.
        2026-08-09T10:00:02Z INF +--------------------------------------------------------+
        2026-08-09T10:00:02Z INF |  Your quick Tunnel has been created! Visit it at:       |
        2026-08-09T10:00:02Z INF |  https://calm-river-fox-42.trycloudflare.com            |
        2026-08-09T10:00:02Z INF +--------------------------------------------------------+
        """
        XCTAssertEqual(TunnelManager.parsePublicURL(from: log),
                       "https://calm-river-fox-42.trycloudflare.com")
    }

    func testTunnel_NoURLYetReturnsNil() {
        let log = "2026-08-09T10:00:00Z INF Requesting new quick Tunnel on trycloudflare.com..."
        XCTAssertNil(TunnelManager.parsePublicURL(from: log),
                     "adres henüz yokken nil dönmeli — aksi halde ölü bağlantı gösterilir")
    }

    /// SSL AÇIK: HTTPS hedeflenmeli ve `--no-tls-verify` bulunmalı.
    ///
    /// HTTP hedeflenirse BRAMPP'ın koyduğu HTTP→HTTPS yönlendirmesi ziyaretçiyi
    /// internette çözülmeyen `https://<ad>` adresine atar ve sayfa hiç açılmaz.
    func testTunnel_CommandForSSLDomain() {
        let d = Domain(name: "shop.test", platform: .php, sslEnabled: true, webServer: .apache)
        let cmd = TunnelManager.buildCommand(for: d, cloudflaredPath: "/opt/homebrew/bin/cloudflared")

        // Hedef IP: alan adını çözmek `.local` uzantısında istek başına 5 sn mDNS
        // zaman aşımına yol açıyordu (ölçüldü: 5,01 sn → 0,012 sn).
        XCTAssertTrue(cmd.contains("https://127.0.0.1:"), "hedef doğrudan IP olmalı: \(cmd)")
        XCTAssertFalse(cmd.contains("https://shop.test"), "ad çözümlemesi yola girmemeli")
        // Ama vhost ve TLS eşleşmesi için ad İKİ yerde verilmeli.
        XCTAssertTrue(cmd.contains("--http-host-header"), "vhost Host başlığıyla seçilir")
        XCTAssertTrue(cmd.contains("--origin-server-name"),
                      "SNI verilmezse sunucu varsayılan sertifikayı sunar ve 421 döner")
        XCTAssertTrue(cmd.contains("--no-tls-verify"), "mkcert sertifikası için gerekli")
        // Sayıya dayalı iddia kırılgandı: alan adı log dosyası yolunda da geçiyor.
        // Bayrakların DEĞERİNE bakılır.
        let tokens = cmd.components(separatedBy: " ")
        for flag in ["--http-host-header", "--origin-server-name"] {
            guard let i = tokens.firstIndex(of: flag), i + 1 < tokens.count else {
                return XCTFail("\(flag) komutta yok: \(cmd)")
            }
            XCTAssertTrue(tokens[i + 1].contains("shop.test"),
                          "\(flag) değeri alan adı olmalı, bulunan: \(tokens[i + 1])")
        }
    }

    /// `--config` verilmezse cloudflared kullanıcının `~/.cloudflared/config.yml` dosyasını okur; oradaki `ingress` kuralı
    /// `--url`in önüne geçer ve seçilen site yerine başka bir site yayınlanırdı (gerçek tünelle görüldü).
    func testTunnel_NeverReadsTheUsersCloudflaredConfig() {
        let site = TunnelManager.buildCommand(for: Domain(name: "shop.test", platform: .php, sslEnabled: true, webServer: .apache))
        let port = TunnelManager.command(to: "http://127.0.0.1:5173", key: TunnelManager.portKey(5173))
        for command in [site, port] {
            XCTAssertTrue(command.contains(" tunnel --config \(Shell.quote(PathConfig.tunnelConfig)) --url "), command)
        }
        XCTAssertFalse(port.contains("--http-host-header"), "portun arkasında eşleşecek bir site yok")
        XCTAssertTrue(port.contains(Shell.quote(PathConfig.tunnelLog(domain: ":5173"))), port)
    }

    /// SSL KAPALI: HTTP hedeflenir ve TLS doğrulaması atlanmaz — atlanacak TLS yok.
    func testTunnel_CommandForPlainDomain() {
        let d = Domain(name: "demo.test", platform: .php, sslEnabled: false, webServer: .apache)
        let cmd = TunnelManager.buildCommand(for: d, cloudflaredPath: "/opt/homebrew/bin/cloudflared")

        XCTAssertTrue(cmd.contains("http://127.0.0.1:"))
        XCTAssertFalse(cmd.contains("https://"))
        XCTAssertFalse(cmd.contains("--no-tls-verify"),
                       "TLS yokken doğrulama atlama bayrağı anlamsız")
        XCTAssertFalse(cmd.contains("--origin-server-name"),
                       "TLS yoksa SNI de yok")
        XCTAssertTrue(cmd.contains("--http-host-header"), "vhost yine ada göre seçilir")
    }


    /// Çalışmayan siteyi paylaşmak ziyaretçiye 502/503 gönderir: adres canlı, içerik yok.
    /// Bu sessiz bir hatadır — paylaşan kişi ancak bağlantıyı gönderdikten sonra öğrenir.
    func testShareBlock_RefusesWhenNothingIsServing() {
        // Node.js alan adı, web sunucusu ayakta ama arka plan uygulaması kapalı
        XCTAssertEqual(
            TunnelManager.shareBlockReason(isEnabled: true, webServerRunning: true,
                                           webServerName: "Nginx",
                                           isAppPlatform: true, appRunning: false),
            .appDown)

        // Web sunucusu kapalı — platform ne olursa olsun engellenir
        XCTAssertEqual(
            TunnelManager.shareBlockReason(isEnabled: true, webServerRunning: false,
                                           webServerName: "Apache",
                                           isAppPlatform: false, appRunning: false),
            .webServerDown("Apache"))

        // Devre dışı alan adının vhost'u yok
        XCTAssertEqual(
            TunnelManager.shareBlockReason(isEnabled: false, webServerRunning: true,
                                           webServerName: "Apache",
                                           isAppPlatform: false, appRunning: false),
            .domainDisabled)
    }

    /// Kapatılan sitenin kaydı, yönetici parolası beklenirken etkin görünür. Adresi o sırada varsayılan siteyi yayınlardı.
    func testShareBlock_RefusesASiteWhoseVHostFileIsGone() async {
        let block = await TunnelManager.shareBlockReason(for: .php(name: "vhostu-yok.test"))
        XCTAssertEqual(block, .domainDisabled)
    }

    /// HTTPS açılınca kayıt hemen değişir, dosya sertifika üretilene kadar eskidir: 443'te varsayılan site yanıt verir.
    func testShareBlock_NeedsTheVHostToServeTheTunnelsPort() {
        for server in WebServer.allCases {
            for var site in [Domain.php(name: "magaza.test", ssl: false, webServer: server), .staticSite(name: "magaza.test", ssl: false, webServer: server),
                             .nodejs(name: "magaza.test", port: 3001, ssl: false, webServer: server)] {
                let old = VHostTemplates.generate(for: site)
                XCTAssertTrue(TunnelManager.servesOrigin(old, site), "\(server) \(site.platform)")
                site.sslEnabled = true
                XCTAssertFalse(TunnelManager.servesOrigin(old, site), "\(server) \(site.platform)")
                XCTAssertTrue(TunnelManager.servesOrigin(VHostTemplates.generate(for: site), site), "\(server) \(site.platform)")
            }
        }
    }

    /// Süresi dolan paylaşım kapanır; süre değiştirilir ya da kaldırılırsa eski bekleyiş yeni süreye dokunmaz.
    func testShareLimit_ClosesOnlyWhenItsOwnTimeIsUp() async throws {
        let manager = TunnelManager(consoleStore: ConsoleStore())
        manager.minute = 0.1
        func share(_ name: String) -> Tunnel { makeTunnel(name, pid: nil, state: .active, startedAt: Date(), url: "https://x.trycloudflare.com") }
        let names = ["biten", "uzatilan", "suresiz", "kaldirilan", "acilan"].map { "\($0).invalid" }
        manager.setTunnelsForTesting(Dictionary(uniqueKeysWithValues: names.map { ($0, share($0)) }))
        manager.limit(names[0], minutes: 1)
        manager.limit(names[1], minutes: 1); manager.limit(names[1], minutes: 1000)
        manager.limit(names[3], minutes: 1); manager.limit(names[3], minutes: 0)
        manager.limit(names[4], minutes: 1)
        var reopened = manager.tunnels; reopened[names[4]] = share(names[4]); manager.setTunnelsForTesting(reopened)      // durdurulup yeniden açıldı
        for _ in 0..<50 where manager.tunnels[names[0]] != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(Set(manager.tunnels.keys), Set(names.dropFirst()))
        XCTAssertNotNil(manager.tunnels[names[1]]?.endsAt); XCTAssertNil(manager.tunnels[names[3]]?.endsAt)
        // Adresi henüz gelmemiş paylaşımın süresi başlamaz.
        manager.setTunnelsForTesting(["a.invalid": makeTunnel("a.invalid", pid: nil, state: .starting, startedAt: Date())])
        manager.limit("a.invalid", minutes: 1); XCTAssertNil(manager.tunnels["a.invalid"]?.endsAt)
    }

    /// Bekçi yaşarken kendiliğinden kapanan tünel ölü görünmeli: bekçinin alt süreci olsaydı toplanmaz, paylaşım açık sanılırdı.
    /// Kaydı bırakılan tünel de yaşamamalı: listede görünmeyen, internete açık bir adres kalırdı.
    func testShareGuard_ReportsADeadTunnelAndLeavesNoneBehind() async throws {
        func spawn() async throws -> Int { let pid = await TunnelManager.spawn("/bin/sleep 20", key: "baska.invalid"); return try XCTUnwrap(pid) }
        func isGone(_ pid: Int) async throws -> Bool {
            for _ in 0..<60 where NativeProcessManager.isAlive(pid) { try await Task.sleep(for: .milliseconds(50)) }
            return !NativeProcessManager.isAlive(pid)
        }
        let died = try await spawn()
        XCTAssertTrue(TunnelManager.isOwned(died) && NativeProcessManager.isAlive(died))
        kill(pid_t(died), SIGKILL)
        let isReaped = try await isGone(died); XCTAssertTrue(isReaped)
        TunnelManager.forgetOwned(died)

        let forgotten = try await spawn()
        XCTAssertTrue(NativeProcessManager.isAlive(forgotten))
        TunnelManager.forgetOwned(forgotten)
        let isClosed = try await isGone(forgotten); XCTAssertTrue(isClosed)
    }

    /// Mac on beş dakika uyuyunca Cloudflare tüneli silmiş, cloudflared 190 kez yeniden denemiş, paylaşım altı saat açık görünmüştü.
    /// Dört dakikalık kopmada ise aynı adresle geri geliyor: o paylaşım kapatılmamalı. Satırlar gerçek günlükten.
    func testTunnelLoss_IsCertainOnlyWhenCloudflareForgotTheTunnel() {
        let up = #"{"level":"info","connIndex":0,"time":"2026-12-31T06:32:54Z","message":"Registered tunnel connection"}"# + "\n"
        let drop = #"{"level":"error","error":"datagram manager error: timeout: no recent network activity","time":"2026-12-31T15:28:18Z","message":"Serve tunnel error"}"# + "\n"
        let gone = #"{"level":"error","event":0,"connIndex":0,"error":"Unauthorized: Tunnel not found","time":"2026-12-31T15:28:19Z","message":"Register tunnel error from server side"}"# + "\n"
        let visit = #"{"level":"error","error":"Incoming request ended abruptly","dest":"https://x.trycloudflare.com/Tunnel not found","message":"Request failed"}"# + "\n"
        func isCertain(_ parts: String...) -> Bool {
            var loss = TunnelManager.TunnelLoss()
            return parts.map { loss.isCertain(adding: Data($0.utf8)) }.last ?? false
        }
        XCTAssertTrue(isCertain(up + drop + gone + gone + gone))
        XCTAssertTrue(isCertain(up, drop, gone, String(gone.prefix(90)), String(gone.dropFirst(90)) + gone), "satır ortasından bölünerek okununca da")
        XCTAssertFalse(isCertain(up, drop, gone, gone))
        XCTAssertFalse(isCertain(up, drop, up, drop, up, drop, up), "kısa kopmalar")
        XCTAssertFalse(isCertain(up, gone, gone, up, gone, gone), "yeniden bağlanınca sayım baştan başlar")
        XCTAssertFalse(isCertain(gone, gone, gone, gone), "hiç bağlanmamış yeni tünel")
        XCTAssertFalse(isCertain(up, visit, visit, visit, visit), "ziyaretçinin yazdığı adres paylaşımı kapatamamalı")
    }

    /// Sunucuda çalışan site, dosyası elle düzenlendi diye paylaşılamaz sayılmamalı; yorumdaki satır da HTTPS sayılmamalı.
    func testShareBlock_ReadsHandEditedHTTPSFiles() {
        let apache = Domain.php(name: "magaza.test", ssl: true, webServer: .apache), nginx = Domain.php(name: "magaza.test", ssl: true, webServer: .nginx)
        for line in ["SSLEngine On", "    SSLEngine   on", "\tsslengine \"on\""] { XCTAssertTrue(TunnelManager.servesOrigin("<VirtualHost *:443>\n\(line)\n", apache), line) }
        for line in ["# SSLEngine on", "SSLEngine off", "SSLEngine optional"] { XCTAssertFalse(TunnelManager.servesOrigin("<VirtualHost *:443>\n\(line)\n", apache), line) }
        for line in ["ssl_certificate\t/a.pem;", "  listen 8443 ssl;", "listen [::]:8443 default_server ssl;"] { XCTAssertTrue(TunnelManager.servesOrigin("server {\n\(line)\n}", nginx), line) }
        for line in ["# ssl_certificate /a.pem;", "listen 8080;  # ssl", "ssl_certificate_key /a.pem;"] { XCTAssertFalse(TunnelManager.servesOrigin("server {\n\(line)\n}", nginx), line) }
    }

    /// Yedekten kopyalanan dosya eski değişiklik tarihini korur; o tarihe bakılsaydı sunucunun hiç görmediği site yüklenmiş sanılırdı.
    func testChangeDate_SeesACopiedOldFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brampp-tarih-\(UUID().uuidString)").path
        XCTAssertTrue(FileHelper.createDirectory(dir)); defer { FileHelper.remove(dir) }
        let old = dir + "/eski.conf", copy = dir + "/kopya.conf"
        XCTAssertTrue(FileHelper.write("x", to: old))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: old)
        let before = Date(); XCTAssertTrue(FileHelper.copy(from: old, to: copy))
        XCTAssertGreaterThan(try XCTUnwrap(FileHelper.changeDate(copy)), before.addingTimeInterval(-0.01))
        XCTAssertNil(FileHelper.changeDate(dir + "/yok.conf"))
    }

    /// `php@8.6` kurulurken `php` paketindeki 8.5 yükseltilip ortadan kalkardı. Kendi paketi olan sürüm kaybolmaz.
    func testBrewInstall_NeverReplacesAnotherVersion() throws {
        let services = Service.defaultServices
        func obstacle(_ id: String, _ kegs: [String: PathConfig.Keg]) throws -> BrewUpdates.Obstacle? {
            BrewUpdates.replacement(byInstalling: try XCTUnwrap(services.first { $0.id == id }), services: services, kegs: kegs)
        }
        let alias = ["php@8.5": PathConfig.Keg(formula: "php", version: "8.5.9_1")]
        XCTAssertEqual(try obstacle("php@8.6", alias), .replaces(service: "PHP 8.5", package: "php", version: "8.6.0", command: "brew services stop php && brew install php@8.5"))
        XCTAssertNil(try obstacle("php@8.4", alias), "eski sürüm kendi paketidir")
        XCTAssertNil(try obstacle("php@8.5", ["php@8.4": .init(formula: "php", version: "8.4.12")]), "8.5 artık kendi paketi, 8.4'e dokunmaz")
        XCTAssertNil(try obstacle("php@8.5", ["php@8.6": .init(formula: "php", version: "8.6.1")]))
        XCTAssertNil(try obstacle("php@8.6", ["php@8.5": .init(formula: "php@8.5", version: "8.5.9")]))
        XCTAssertNil(try obstacle("nginx", alias))
    }

    /// Her şey yerindeyse engel YOK — PHP/statik alan adları uygulama süreci istemez.
    func testShareBlock_AllowsWhenReady() {
        XCTAssertNil(TunnelManager.shareBlockReason(isEnabled: true, webServerRunning: true,
                                                    webServerName: "Apache",
                                                    isAppPlatform: false, appRunning: false),
                     "PHP/statik için uygulama süreci gerekmez")
        XCTAssertNil(TunnelManager.shareBlockReason(isEnabled: true, webServerRunning: true,
                                                    webServerName: "Nginx",
                                                    isAppPlatform: true, appRunning: true))
    }

    /// Sıra önemli: en temeldeki eksik önce bildirilmeli. Web sunucusu kapalıyken
    /// "uygulama çalışmıyor" demek kullanıcıyı yanlış yere bakmaya gönderir.
    func testShareBlock_ReportsMostFundamentalCauseFirst() {
        // Üçü de eksik → devre dışı olduğu bildirilmeli
        XCTAssertEqual(
            TunnelManager.shareBlockReason(isEnabled: false, webServerRunning: false,
                                           webServerName: "Nginx",
                                           isAppPlatform: true, appRunning: false),
            .domainDisabled)
        // Etkin ama sunucu ve uygulama kapalı → sunucu bildirilmeli, uygulama değil
        XCTAssertEqual(
            TunnelManager.shareBlockReason(isEnabled: true, webServerRunning: false,
                                           webServerName: "Nginx",
                                           isAppPlatform: true, appRunning: false),
            .webServerDown("Nginx"))
    }


    /// Veritabanı/önbellek portları paylaşıma KAPALI.
    ///
    /// Quick Tunnel yalnızca HTTP taşıdığı için bir MySQL istemcisi zaten bağlanamaz;
    /// asıl mesele bu servislerin geliştirme makinesinde çoğunlukla parolasız durması.
    /// Port elle girildiğinden yanlış yazım gerçek bir ihtimal.
    func testPortShare_RefusesDatabaseAndCachePorts() {
        for (port, name) in [(3306, "MariaDB/MySQL"), (5432, "PostgreSQL"),
                             (6379, "Redis"), (11211, "Memcached"), (27017, "MongoDB")] {
            XCTAssertEqual(TunnelManager.portRefusal(port: port, isListening: true),
                           .reservedService(name), "port \(port) reddedilmeli")
        }
    }

    func testPortShare_RefusesClosedAndInvalidPorts() {
        XCTAssertEqual(TunnelManager.portRefusal(port: 5173, isListening: false), .notListening,
                       "dinlenmeyen port boş adres verirdi")
        XCTAssertEqual(TunnelManager.portRefusal(port: 0, isListening: true), .outOfRange)
        XCTAssertEqual(TunnelManager.portRefusal(port: 70000, isListening: true), .outOfRange)
        // Sıra: aralık denetimi önce — 99999 aynı zamanda dinlenmiyor ama asıl sorun aralık
        XCTAssertEqual(TunnelManager.portRefusal(port: 99999, isListening: false), .outOfRange)
    }

    func testPortShare_AllowsOrdinaryDevPort() {
        XCTAssertNil(TunnelManager.portRefusal(port: 5173, isListening: true))
        XCTAssertNil(TunnelManager.portRefusal(port: 3000, isListening: true))
        XCTAssertEqual(TunnelManager.portKey(5173), ":5173",
                       "port paylaşımları alan adı olmadığı için sentetik anahtar kullanır")
    }

    /// Kullanıcıya teknik hedef değil sitenin kendi adresi gösterilmeli.
    func testTunnel_ShowsSiteAddressNotTheIPTarget() {
        let d = Domain(name: "shop.test", platform: .php, sslEnabled: true, webServer: .apache)
        XCTAssertTrue(TunnelManager.displayOrigin(for: d).contains("shop.test"))
        XCTAssertFalse(TunnelManager.displayOrigin(for: d).contains("127.0.0.1"))
        XCTAssertTrue(TunnelManager.origin(for: d).contains("127.0.0.1"))
    }

    // MARK: - Konsol log dosyası

    /// `.progress` YAZILMAZ: brew'un ilerleme çubuğu saniyede onlarca satır üretir,
    /// bilgi taşımaz ve dosyayı kullanılamaz hâle getirir.
    func testConsoleLogFile_SkipsProgressLines() {
        XCTAssertFalse(ConsoleLogFile.shouldPersist(.progress))
        for type in [ConsoleEntryType.info, .success, .warning, .error, .command] {
            XCTAssertTrue(ConsoleLogFile.shouldPersist(type), "\(type) yazılmalı")
        }
    }

    /// Çok satırlı çıktıda HER fiziksel satır kendi zaman damgasını almalı;
    /// aksi halde tarihe göre süzme ilk satırdan sonrasını kaçırır.
    func testConsoleLogFile_StampsEveryPhysicalLine() {
        let out = ConsoleLogFile.format(date: Date(), level: "ERROR", text: "bir\niki\nüç")
        let lines = out.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        for line in lines {
            XCTAssertTrue(line.contains("[ERROR]"), "her satır düzey etiketi taşımalı: \(line)")
        }
        XCTAssertTrue(out.hasSuffix("\n"), "dosyaya eklemede satır sonu korunmalı")
    }

    /// Silinecek dosyalar ADINDAN çözülür, mtime'dan değil: yedekten dönen bir
    /// dosyanın değiştirilme tarihi bugünü gösterebilir.
    func testConsoleLogFile_PrunesByNameNotModificationTime() {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        let now = Date()
        func name(_ daysAgo: Int) -> String {
            let d = Calendar.current.date(byAdding: .day, value: -daysAgo, to: now)!
            return "console-\(fmt.string(from: d)).log"
        }
        let files = [name(0), name(3), name(7), name(20), "not-a-log.txt", "console-bozuk.log"]
        let removed = ConsoleLogFile.pruneOldFiles(now: now, fileNames: files)

        XCTAssertTrue(removed.contains(name(20)), "20 günlük dosya silinmeli")
        XCTAssertFalse(removed.contains(name(0)), "bugünün dosyası durmalı")
        XCTAssertFalse(removed.contains(name(3)), "3 günlük dosya durmalı")
        XCTAssertFalse(removed.contains("not-a-log.txt"), "ilgisiz dosyaya dokunulmamalı")
        XCTAssertFalse(removed.contains("console-bozuk.log"), "tarihi çözülemeyen dosya silinmemeli")
    }

    // MARK: - read_log süzgeçleri

    func testReadLogFilter_LevelWarningIncludesErrors() {
        // "Sorunları göster" diyen kullanıcı hatayı dışarıda bırakmak istemez.
        XCTAssertTrue(MCPServer.logLineMatches(level: "warning", search: nil,
                                               entryLabel: "ERROR", text: "patladı"))
        XCTAssertTrue(MCPServer.logLineMatches(level: "warning", search: nil,
                                               entryLabel: "WARN", text: "dikkat"))
        XCTAssertFalse(MCPServer.logLineMatches(level: "warning", search: nil,
                                                entryLabel: "INFO", text: "olağan"))
    }

    func testReadLogFilter_ErrorIsStrictAndSearchIsCaseInsensitive() {
        XCTAssertFalse(MCPServer.logLineMatches(level: "error", search: nil,
                                                entryLabel: "WARN", text: "uyarı"))
        XCTAssertTrue(MCPServer.logLineMatches(level: "all", search: "NGINX",
                                               entryLabel: "INFO", text: "nginx başlatıldı"))
        XCTAssertFalse(MCPServer.logLineMatches(level: "all", search: "apache",
                                                entryLabel: "INFO", text: "nginx başlatıldı"))
    }

    func testReadLogFilter_ParsesFileLine() {
        let p = MCPServer.parseFileLogLine("2026-08-09 14:03:11 [ERROR] mariadb başlatılamadı")
        XCTAssertEqual(p?.date, "2026-08-09 14:03:11")
        XCTAssertEqual(p?.label, "ERROR")
        XCTAssertEqual(p?.text, "mariadb başlatılamadı")
        XCTAssertNil(MCPServer.parseFileLogLine("düz metin, biçime uymuyor"))
    }

    /// Paylaşım araçları YAZMA izni ister ve varsayılan Erişim yok'tur —
    /// ajanın makineyi kendiliğinden internete açamaması buna bağlı.
    func testSharingScope_DefaultsToNoAccess() {
        let fresh = AppSettings()
        XCTAssertEqual(MCPScope.sharing.permission(in: fresh), .none,
                       "paylaşım varsayılan olarak KAPALI olmalı")
        XCTAssertNotEqual(MCPScope.domains.permission(in: fresh), .none,
                          "diğer alanların varsayılanı değişmemeli")
    }

    func testSkills_HaveDistinctInstallPaths() {
        XCTAssertNotEqual(ClaudeIntegration.skillPath, ClaudeIntegration.mysqlSkillPath)
        XCTAssertNotEqual(ClaudeIntegration.skillDirectory, ClaudeIntegration.mysqlSkillDirectory)
        XCTAssertTrue(ClaudeIntegration.mysqlSkillPath.hasSuffix("/brampp_mysql/SKILL.md"))
    }

    /// Beceri metni portu SABİT yazarsa, portunu değiştiren kullanıcının ajanına yanlış
    /// uç nokta anlatılır. Şablonda yer tutucu olmalı, yazılan metinde kalmamalı.
    func testMCPToolsSkill_PortPlaceholderIsSubstituted() {
        XCTAssertTrue(MCPToolsSkill.markdown.contains(MCPToolsSkill.portPlaceholder),
                      "şablonda {{PORT}} yer tutucusu olmalı")

        let rendered = MCPToolsSkill.rendered(port: 9123)
        XCTAssertFalse(rendered.contains(MCPToolsSkill.portPlaceholder),
                       "yazılan metinde yer tutucu kalmamalı")
        XCTAssertTrue(rendered.contains("http://127.0.0.1:9123/mcp"),
                      "uç nokta gerçek portu göstermeli")
        XCTAssertFalse(rendered.contains("http://127.0.0.1:8765/mcp"),
                       "sabit port kalmamalı")
    }

    // MARK: - ClaudeIntegration: Codex TOML

    /// Yalnızca `[` önekine bakmak, çok satırlı bir TOML dizisinin ("[\"A\",\"1\"]," gibi)
    /// satırlarını tablo başlığı sanıyordu.
    func testIsTableHeader_RejectsArrayRows() {
        XCTAssertTrue(ClaudeIntegration.isTableHeader("[mcp_servers.brampp]"))
        XCTAssertTrue(ClaudeIntegration.isTableHeader("  [tool.x]   # yorum"))
        XCTAssertTrue(ClaudeIntegration.isTableHeader("[[array.of.tables]]"))

        XCTAssertFalse(ClaudeIntegration.isTableHeader("[\"A\",\"1\"],"), "dizi satırı başlık değil")
        XCTAssertFalse(ClaudeIntegration.isTableHeader("[1, 2, 3]"), "virgül içeren dizi başlık değil")
        XCTAssertFalse(ClaudeIntegration.isTableHeader("env_matrix = ["))
        XCTAssertFalse(ClaudeIntegration.isTableHeader("]"))
        XCTAssertFalse(ClaudeIntegration.isTableHeader("["))
        XCTAssertFalse(ClaudeIntegration.isTableHeader("[eksik.kapanis"))
    }

    /// Silme taraması dizi satırında erken durursa BRAMPP tablosunun kalıntısı dosyada
    /// kalır ve sonraki tabloların içine karışır.
    func testApplyCodexBlock_RemovalSkipsMultilineArray() {
        let toml = """
        [mcp_servers.brampp]
        url = "http://127.0.0.1:8765/mcp"
        env_matrix = [
        ["A","1"],
        ["B","2"],
        ]

        [mcp_servers.other]
        command = "x"

        """
        let out = ClaudeIntegration.applyCodexBlock(nil, to: toml)
        XCTAssertFalse(out.contains("mcp_servers.brampp"), "tablo silinmeli")
        XCTAssertFalse(out.contains("env_matrix"), "tabloya ait dizi de silinmeli")
        XCTAssertFalse(out.contains("[\"B\",\"2\"]"), "dizi satırları artık kalmamalı")
        XCTAssertTrue(out.contains("[mcp_servers.other]"), "başka sunucu korunmalı")
        XCTAssertTrue(out.contains("command = \"x\""))
    }

    /// BOM'lu dosyada başlık tanınmazsa ikinci bir `[mcp_servers.brampp]` eklenir ve
    /// TOML geçersiz olur.
    func testApplyCodexBlock_BOMDoesNotDuplicateTable() {
        XCTAssertTrue(ClaudeIntegration.isCodexTableHeader("\u{FEFF}[mcp_servers.brampp]"))
        XCTAssertTrue(ClaudeIntegration.isTableHeader("\u{FEFF}[tool.x]"))

        let toml = "\u{FEFF}[mcp_servers.brampp]\nurl = \"http://127.0.0.1:1111/mcp\"\n"
        let block = "[mcp_servers.brampp]\nurl = \"http://127.0.0.1:8765/mcp\"\n"
        let out = ClaudeIntegration.applyCodexBlock(block, to: toml)

        let count = out.components(separatedBy: "[mcp_servers.brampp]").count - 1
        XCTAssertEqual(count, 1, "tablo iki kez yazılmamalı")
        XCTAssertTrue(out.contains("8765"), "yeni port yazılmalı")
        XCTAssertFalse(out.contains("1111"), "eski tablo değiştirilmeli")
    }

    // MARK: - ClaudeIntegration: AGENTS.md işaretçileri

    /// START var END yok: kaldırma yapılırsa dosyanın geri kalanı (kullanıcının kendi
    /// talimatları) silinirdi. Bu durum "bozuk" sayılmalı ve metne DOKUNULMAMALI.
    func testAgentsBlockState_UnterminatedMarkerIsBroken() {
        let text = "# Kendi notlarım\n" + ClaudeIntegration.agentsStart + "\nyarım blok\n"
        guard case .broken = ClaudeIntegration.agentsBlockState(in: text) else {
            return XCTFail("eşleşmeyen işaretçi .broken olmalıydı")
        }
        XCTAssertEqual(ClaudeIntegration.applyAgentsBlock(nil, to: text, at: .broken), text,
                       "bozuk işaretçide metin değiştirilmemeli")
    }

    /// Gerçek senaryo: yarım blok üstüne kurulum yapılınca 2 START + 1 END oluşur.
    /// İlk START ile tek END arasındaki KULLANICI içeriği silinmemeli.
    func testAgentsBlockState_TwoStartsOneEndIsBroken() {
        let text = ClaudeIntegration.agentsStart + "\nESKI-BLOK\n"
            + "KULLANICI-ICERIGI\n"
            + ClaudeIntegration.agentsStart + "\nYENI-BLOK\n" + ClaudeIntegration.agentsEnd + "\n"

        let state = ClaudeIntegration.agentsBlockState(in: text)
        guard case .broken = state else {
            return XCTFail("2 START + 1 END .broken olmalıydı")
        }
        let out = ClaudeIntegration.applyAgentsBlock(nil, to: text, at: state)
        XCTAssertTrue(out.contains("KULLANICI-ICERIGI"), "kullanıcı içeriği silinmemeli")
        XCTAssertEqual(out, text)
    }

    /// Birden çok TAM çift varsa yalnızca İLKİ hedeflenir; aradaki içerik korunur.
    func testApplyAgentsBlock_OnlyFirstCompletePairIsReplaced() {
        let s = ClaudeIntegration.agentsStart
        let e = ClaudeIntegration.agentsEnd
        let text = s + "\nBLOK-BIR\n" + e + "\nARADAKI-NOT\n" + s + "\nBLOK-IKI\n" + e + "\n"

        let state = ClaudeIntegration.agentsBlockState(in: text)
        guard case .valid = state else { return XCTFail("dönüşümlü çiftler geçerli olmalı") }

        let out = ClaudeIntegration.applyAgentsBlock(nil, to: text, at: state)
        XCTAssertFalse(out.contains("BLOK-BIR"), "ilk blok kaldırılmalı")
        XCTAssertTrue(out.contains("ARADAKI-NOT"), "aradaki kullanıcı notu korunmalı")
        XCTAssertTrue(out.contains("BLOK-IKI"), "ikinci çifte dokunulmamalı")
    }

    /// İşaretçi yokken kurulum blok ekler; kullanıcının mevcut içeriği başta kalır.
    func testApplyAgentsBlock_AppendsWhenNoMarkers() {
        let text  = "# Kendi talimatlarım\n"
        let block = ClaudeIntegration.agentsStart + "\nyeni\n" + ClaudeIntegration.agentsEnd

        let state = ClaudeIntegration.agentsBlockState(in: text)
        guard case .none = state else { return XCTFail("işaretçi yok, .none beklenirdi") }

        let out = ClaudeIntegration.applyAgentsBlock(block, to: text, at: state)
        XCTAssertTrue(out.hasPrefix("# Kendi talimatlarım\n"))
        XCTAssertTrue(out.contains(block))
        // Kaldırma isteğinde ise yapacak bir şey yok
        XCTAssertEqual(ClaudeIntegration.applyAgentsBlock(nil, to: text, at: state), text)
    }

    // MARK: - db_query: SQL sınırı

    /// Kabul edilen ifadenin düzeyi; reddedildiyse `nil`.
    private func sqlAccess(_ sql: String, _ engine: SQLGate.Engine = .mysql) -> SQLGate.Access? {
        if case .accepted(_, let access, _) = SQLGate.inspect(sql, engine: engine) { return access }
        return nil
    }

    /// Meşru okumalar bayrak istememeli — özellikle tehlikeli kelimeyi dizge, fonksiyon adı ya
    /// da "CHARACTER SET" bağlamında taşıyanlar. `SELECT REPLACE(…)` reddedilip istemciye yıkıcı
    /// bayrak öneriliyordu.
    func testSQLGate_ReadsPassWithoutFlags() {
        for sql in ["SELECT 1+1 AS toplam", "  (SELECT 1) UNION (SELECT 2)", "SELECT 'delete me' AS note",
                    "SELECT updated_at FROM t OFFSET 5", "SELECT REPLACE(url,'http:','https:') FROM t",
                    "SELECT * FROM t WHERE id = 1 FOR UPDATE", "WITH t AS (SELECT 1 AS n) SELECT n FROM t",
                    "WITH t AS (SELECT REPLACE(a,'x','y') FROM u) SELECT * FROM t FOR  UPDATE",
                    "SHOW CREATE TABLE users", "SHOW CHARACTER SET LIKE 'utf8%'", "SELECT @@character_set_client",
                    "DESCRIBE users", "EXPLAIN SELECT 1", "EXPLAIN DELETE FROM users", "ANALYZE FORMAT=JSON SELECT 1",
                    "-- açıklama\r\n/* blok */ SELECT 1;", "SELECT 1; -- sonda yorum", "SELECT 'a;b' AS x"] {
            XCTAssertEqual(sqlAccess(sql), .read, "okuma sayılmalı: \(sql)")
        }
        for sql in ["SELECT $$a;b$$, $t$ ' $t$, E'\\';', data #> '{a;b}' FROM t", "SELECT date'2026-01-01', foo$$bar FROM t",
                    "SELECT 1 /* dış /* iç ; */ hâlâ yorum ; */", "SELECT '\\', 'x;y'"] {
            XCTAssertEqual(sqlAccess(sql, .postgres), .read, "okuma sayılmalı: \(sql)")
        }
    }

    /// **Bir satır güncellemek ile bir tabloyu düşürmek aynı izne bağlanamaz.**
    func testSQLGate_SeparatesRoutineWritesFromDataLoss() {
        for sql in ["INSERT INTO users (name) VALUES ('a')", "UPDATE users SET name = 'b' WHERE id = 1",
                    "REPLACE INTO users (id, name) VALUES (1, 'c')", "insert into t select * from u -- delete",
                    "WITH a AS (SELECT 1 n) UPDATE t, a SET t.x = a.n", "ANALYZE UPDATE t SET x = 1"] {
            XCTAssertEqual(sqlAccess(sql), .write, "sıradan yazma sayılmalı: \(sql)")
        }
        for sql in ["DELETE FROM users WHERE id = 1", "DROP TABLE users", "DROP/**/TABLE users", "TRUNCATE users",
                    "ALTER TABLE users ADD COLUMN x INT", "CREATE TABLE t (id INT)", "GRANT ALL ON *.* TO 'x'@'localhost'",
                    "SET GLOBAL read_only = 0", "CALL temizle()", "EXECUTE IMMEDIATE 'DROP TABLE t'",
                    "WITH a AS (SELECT 1 n) DELETE FROM t WHERE id IN (SELECT n FROM a)", "ANALYZE DELETE FROM t",
                    "DESC ANALYZE DELETE FROM t", "SELECT1", "bilinmeyen komut"] {
            XCTAssertEqual(sqlAccess(sql), .destructive, "ayrıca allow_destructive istemeli: \(sql)")
        }
        for sql in ["WITH d AS (DELETE FROM users RETURNING *) SELECT count(*) FROM d", "EXPLAIN ANALYSE DELETE FROM t",
                    "MERGE INTO t USING s ON t.id = s.id WHEN MATCHED THEN DELETE", "DO $$ BEGIN DELETE FROM t; END $$",
                    // Salt-okunur işlem bunları durdurmaz: EXPLAIN okuma sayılır, işlevler tablo değiştirmez.
                    "EXPLAIN ANALYZE CREATE TABLE y AS SELECT 1", "EXPLAIN (\"analyze\") SELECT * INTO y FROM t",
                    "SELECT pg_terminate_backend(5)", "SELECT \"pg_reload_conf\"()", "SELECT pg_stat_reset()"] {
            XCTAssertEqual(sqlAccess(sql, .postgres), .destructive, "ayrıca allow_destructive istemeli: \(sql)")
        }
        XCTAssertEqual(sqlAccess("MERGE INTO t USING s ON t.id = s.id WHEN MATCHED THEN UPDATE SET x = 1", .postgres), .write)
        for sql in ["EXPLAIN INSERT INTO t VALUES (1)", "EXPLAIN SELECT 'into' FROM t", "SELECT * FROM pg_replication_slots",
                    "SELECT pid FROM pg_stat_activity"] {
            XCTAssertEqual(sqlAccess(sql, .postgres), .read, sql)
        }
        // NO_BACKSLASH_ESCAPES açık bir sunucuda ilk dizge `'\'`dir ve silme çalışır.
        XCTAssertEqual(sqlAccess("WITH a AS (SELECT '\\' AS x) DELETE FROM t WHERE 'UPDATE'='UPDATE'"), .destructive)
        XCTAssertEqual(sqlAccess("WITH a AS (SELECT 1) SELECT * FROM kayit WHERE islem = 'delete'"), .read)
        XCTAssertEqual(sqlAccess("INSERT INTO kayit(islem) VALUES ('delete')"), .write)
    }

    /// Dosyaya ulaşan ifade HİÇBİR bayrakla kabul edilmez. `LOAD_FıLE` (noktasız ı) dahil:
    /// MariaDB fonksiyon adını harf dönüştürerek arar ve onunla da dosyayı okur (denendi).
    func testSQLGate_RefusesFileAccessWhateverTheFlags() {
        for sql in ["SELECT LOAD_FILE('/etc/hosts')", "SELECT load_file/**/('/etc/hosts')", "SELECT LOAD_FıLE('/etc/hosts')",
                    "SELECT `LOÀD_FİLE`('/etc/hosts')", "INSERT INTO t SELECT LOAD_FILE('/etc/hosts')",
                    "SELECT 1 INTO OUTFILE '/tmp/x'", "SELECT 1 INTO/**/DUMPFILE '/tmp/x'", "SELECT 1 /*! INTO OUTFILE '/tmp/x' */",
                    // Sürüm numarası kelimeye BİTİŞİK: ikisi de çalışıyordu (biri okudu, biri yazdı).
                    "SELECT /*!50000LOAD_FILE('/etc/hosts')*/", "SELECT 1 INTO /*M!100000OUTFILE '/tmp/x'*/",
                    "SELECT '\\', /*!50000LOAD_FILE('/etc/hosts')*/, '\\'",
                    "LOAD DATA LOCAL INFILE '/etc/hosts' INTO TABLE t", "INSTALL SONAME 'x'", "SET GLOBAL general_log_file = '/tmp/x.php'"] {
            XCTAssertNil(sqlAccess(sql), "reddedilmeliydi: \(sql)")
        }
        for sql in ["SELECT pg_read_file('/etc/hosts')", "SELECT \"pg_read_binary_file\"('/etc/hosts')", "SELECT pg_ls_dir('/')",
                    "SELECT lo_import('/etc/hosts')", "COPY t FROM '/etc/hosts'", "COPY t TO PROGRAM 'sh'",
                    "SELECT U&\"pg_re\\0061d_file\"('/etc/hosts')", "SELECT query_to_xml('SELECT pg_read_' || 'file(''/x'')', true, false, '')"] {
            XCTAssertNil(sqlAccess(sql, .postgres), "reddedilmeliydi: \(sql)")
        }
        // Benzeyen adlar ve yolu yalnızca OKUMAK engellenmez.
        XCTAssertEqual(sqlAccess("SELECT load_files, outfile_id, 'dosya_yolu' FROM t"), .read)
        XCTAssertEqual(sqlAccess("SELECT @@general_log_file"), .read)
    }

    /// İkinci ifade nerede saklanırsa saklansın. İlk ikisi eski ayrıştırıcıyı geçiyordu: MariaDB
    /// `--`dan sonra BOŞLUK arar ve `/*M! */` gövdesini çalıştırır. PostgreSQL'de tek ifadeyi
    /// sunucu zorlamaz, sınır ayrıştırıcının kendisidir: emin olunamayan metin de reddedilir.
    func testSQLGate_RefusesASecondStatementHoweverItIsHidden() {
        for sql in ["SELECT 1--1; DROP TABLE t", "SELECT 1 /*M! ; DROP TABLE t */", "SELECT 1 /*!50000 ; DROP TABLE t */",
                    "SELECT 1 -- x\r\n; DROP TABLE t", "SELECT 1 # x\n; DROP TABLE t", "SELECT 'a''b'; DROP TABLE t",
                    "INSERT INTO a SELECT * FROM b; DROP TABLE b", "/*! DROP TABLE t */", "/*M!100000 DROP TABLE t */ SELECT 1",
                    // Sunucuya göre YORUM olan bir gövdedeki tırnak, ardından gelen DELETE'i saklıyordu.
                    "ANALYZE /*!999999 INSERT \" */ DELETE FROM t WHERE id=1 /*!999999 \" */",
                    "\\! touch /tmp/x", "USE mysql", "", " ;; "] {
            XCTAssertNil(sqlAccess(sql), "reddedilmeliydi: \(sql)")
        }
        for sql in ["SELECT '\\'; DROP TABLE t; --'", "SELECT 1 # 2; DROP TABLE t", "SELECT $$ ' $$; DROP TABLE t; --'",
                    "SELECT 1 -- x\r; DROP TABLE t", "SELECT 1 /* /* */ */; DROP TABLE t",
                    "SELECT E'a'\n'\\'' ; DROP TABLE t; --'",      // satır sonuyla SÜREN kaçışlı dizge
                    "SELECT 1E'\\'' ; DROP TABLE t; --'",          // sayı + E'…'
                    "SELECT 1a$$; DROP TABLE t; --$$",              // PostgreSQL 14: 1 + "a$$" adı
                    "SELECT $1$$'$$ ; DROP TABLE t; --'", "SELECT 'kapanmamış", "SELECT $a$ kapanmamış $b$"] {
            XCTAssertNil(sqlAccess(sql, .postgres), "reddedilmeliydi: \(sql)")
        }
        // Dizgedeki `/*!` yorum değildir: CSS ve JS lisans satırları böyle başlar.
        XCTAssertEqual(sqlAccess("INSERT INTO sayfa(css) VALUES ('/*! normalize */ body{}')"), .write)
        // Yordam gövdesindeki `;` MySQL'de geçer: orada tek ifadeyi sunucu zorlar (`PREPARE`).
        XCTAssertEqual(sqlAccess("CREATE PROCEDURE p() BEGIN SELECT 1; SELECT 2; END"), .destructive)
    }

    /// Kullanıcının SQL'i istemciye METİN olarak ulaşmamalı: `\!` istemcinin KABUK komutudur ve
    /// yalnızca okuma izniyle çalışıyordu; Türkçe harfler de argümanda ayrışıp bozuk yazılıyordu.
    func testSQLGate_ScriptCarriesTheStatementOnlyAsHex() throws {
        let sql = "SELECT 'Şişli' AS ad \\! touch /tmp/x"
        let read = SQLGate.mysqlScript(sql: sql, access: .read, timeoutSeconds: 60, isMariaDB: true)
        XCTAssertTrue(read.utf8.allSatisfy { $0 < 0x80 }, "betik saf ASCII olmalı")
        XCTAssertFalse(read.contains("\\") || read.contains("touch"), "SQL metni betiğe sızdı")
        let hex = try XCTUnwrap(read.range(of: "(?<=X')[0-9a-f]+(?=')", options: .regularExpression).map { Array(read[$0].utf8) })
        let bytes = stride(from: 0, to: hex.count, by: 2).map { UInt8(String(decoding: hex[$0..<$0 + 2], as: UTF8.self), radix: 16)! }
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), sql)
        XCTAssertTrue(read.contains("START TRANSACTION READ ONLY;") && read.contains("max_statement_time = 60;"))
        // Sunucudaki satır sınırı saklı işlevlerin içindeki döngüleri de keser: `SELECT toplam()`
        // sessizce yanlış sayı döndürür. Sınır istemcinin çıktısında uygulanır (`readLimit`).
        XCTAssertFalse(read.contains("sql_select_limit"))
        XCTAssertEqual(SQLGate.readLimit(rows: 100).lines, 102, "sütun adları + 'daha var' satırı")

        let write = SQLGate.mysqlScript(sql: "UPDATE t SET a=1", access: .write, timeoutSeconds: 5, isMariaDB: false)
        XCTAssertFalse(write.contains("READ ONLY"))
        XCTAssertTrue(write.contains("max_execution_time = 5000;") && write.hasSuffix("COMMIT;\n"))
    }

    /// Yazma "çalıştırıldı" ile yetinmemeli: `WHERE`i hiçbir satırı tutmayan UPDATE de başarılıdır.
    /// Boş metinli satır da bir satırdır; "0 satır" demek kaydı yok sanmaktır.
    func testSQLGate_RendersRowsAndAffectedCounts() {
        func yaz(_ out: String) -> String { SQLGate.renderMySQL(out, access: .write, rowLimit: 10) }
        let isaret = "brampp-rowcount\tROW_COUNT()\tLAST_INSERT_ID()\t@@warning_count\nbrampp-rowcount"
        XCTAssertEqual(yaz("\(isaret)\t0\t0\t0\n"), "0 satır etkilendi")
        XCTAssertTrue(yaz("\(isaret)\t3\t41\t1\n").hasPrefix("3 satır etkilendi, son eklenen id: 41, 1 uyarı"))
        XCTAssertEqual(yaz("id\n7\n\(isaret)\t-1\t7\t0\n"), "id\n7\n(1 satır)\nson eklenen id: 7")
        // Sütun adları gelmezse (my.cnf'te `silent`) uygulama ÇÖKMEMELİ — yazma çoktan işlenmiştir
        XCTAssertEqual(yaz("brampp-rowcount\t2\t0\t0\n"), "2 satır etkilendi")

        func oku(_ out: String, _ limit: Int = 10) -> String { SQLGate.renderMySQL(out, access: .read, rowLimit: limit) }
        XCTAssertEqual(oku("id\tad\n1\tŞişli\n"), "id\tad\n1\tŞişli\n(1 satır)")
        XCTAssertEqual(oku("ad\n\n"), "ad\n\n(1 satır)")
        XCTAssertEqual(oku("ad\nsonu CR\r\nb\n"), "ad\nsonu CR\r\nb\n(2 satır)")
        XCTAssertEqual(oku(""), "0 satır")
        XCTAssertTrue(oku("n\n1\n2\n3\n", 2).hasPrefix("n\n1\n2\n(ilk 2 satır; daha fazla satır var"))
        XCTAssertTrue(oku("n\n" + String(repeating: "x", count: 9_000) + "\n").contains("…[+1000 karakter]"))
        let uzun = oku("n\n" + String(repeating: String(repeating: "y", count: 7_000) + "\n", count: 10))
        XCTAssertTrue(uzun.count < 61_000 && uzun.contains("(ilk 8 satır; yanıt çok uzadı"))
        XCTAssertTrue(SQLGate.renderMySQL("n\n1\n", access: .read, rowLimit: 10, cut: true).contains("(ilk 1 satır; yanıt çok uzadı"),
                      "bayt sınırında kesilen çıktı eksiksiz sanılmamalı")
    }

    /// İstemciler sayıyı ve doğru/yanlışı METİN olarak da gönderiyor. Sessizce yok saymak
    /// varsayılanı uygulatırdı: süre uzamaz, `"false"` denilen veritabanı yine de oluşurdu.
    func testMCPArguments_AreBroughtToTheSchemaType() throws {
        let schema: [String: Any] = ["properties": ["n": ["type": "integer"], "b": ["type": "boolean"], "s": ["type": "string"]]]
        func typed(_ json: String) throws -> [String: Any] {
            let a = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return try MCPServer.typed(a, schema: schema).get()
        }
        for (gelen, beklenen) in [("600", 600), ("\"600\"", 600), ("50.0", 50), ("\" -3 \"", -3)] {
            XCTAssertEqual(try typed("{\"n\": \(gelen)}")["n"] as? Int, beklenen, gelen)
        }
        for (gelen, beklenen) in [("true", true), ("\"false\"", false), ("\"True\"", true), ("0", false)] {
            XCTAssertEqual(try typed("{\"b\": \(gelen)}")["b"] as? Bool, beklenen, gelen)
        }
        XCTAssertNil(try typed(#"{"n": null}"#)["n"], "null, gönderilmemiş demektir")
        XCTAssertEqual(try typed(#"{"s": "600", "bilinmeyen": 1.5}"#)["s"] as? String, "600")
        XCTAssertEqual(try typed(#"{"s": 12345678}"#)["s"] as? String, "12345678", "sayı gelen parola yok sayılsaydı site parolasız açılırdı")
        XCTAssertEqual(try typed(#"{"s": 8.3}"#)["s"] as? String, "8.3", "PHP sürümü 8.300000000000001 olurdu")
        for bozuk in [#"{"n": "çok"}"#, #"{"n": 50.5}"#, #"{"b": "belki"}"#, #"{"s": true}"#, #"{"s": ["a"]}"#] {
            XCTAssertThrowsError(try typed(bozuk), bozuk)
        }
    }

    /// psql'in hizalı çıktısı 30 bin karakterlik tek bir hücreyle boşluğa boğuluyor, çok satırlı hücre
    /// de birkaç satır sayılıyordu: `OFFSET 5` ile süren istemci veri atlıyordu.
    func testSQLGate_PostgresAnswerCountsRecordsNotLines() {
        let f = SQLGate.pgField, r = SQLGate.pgRecord
        func oku(_ s: String, _ limit: Int = 5, cut: Bool = false) -> String { SQLGate.renderPostgres(s, rowLimit: limit, cut: cut) }
        XCTAssertEqual(oku("id\(f)metin\(r)1\(f)a\nb\tc\\d\(r)2\(f)NULL\(r)(2 rows)\n"), "id\tmetin\n1\ta\\nb\\tc\\\\d\n2\tNULL\n(2 satır)")
        XCTAssertEqual(oku("id\(r)1\(r)2\(r)(2 rows)\nINSERT 0 2\n", 1),
                       "id\n1\n(ilk 1 satır; daha fazla satır var — max_rows ile artırın ya da LIMIT/OFFSET kullanın)\nINSERT 0 2")
        XCTAssertEqual(oku("UPDATE 0\n"), "UPDATE 0")
        XCTAssertTrue(oku("column_name\(r)(0 rows)\n").hasSuffix("(0 satır)"), "db_describe boş tabloyu bundan anlar")
        XCTAssertEqual(oku("a\(r)1\(r)2\(r)", 1, cut: true).components(separatedBy: "\n").count, 3, "kesik çıktının sonu veri sayılmamalı")
        let uzun = oku("a\(r)" + String(repeating: "x", count: 30_000) + "\(r)kisa\(r)(2 rows)\n")
        XCTAssertTrue(uzun.contains("\nkisa\n") && uzun.count < 9_000, "uzun hücre kırpılmalı, diğer satırlar kalmalı")
    }

    /// Hata, SORGUYU YAZANA ait olmalı: istemci bizim betiğimizi basıp onun satır numarasını veriyor.
    func testSQLGate_ErrorTextPointsAtTheCallersStatement() {
        let stderr = "mysql: Deprecated program name. It will be removed\n--------------\nEXECUTE brampp_stmt\n--------------\n\n"
            + "ERROR 1054 (42S22) at line 5: Unknown column 'x' in 'SELECT'\n"
        XCTAssertEqual(SQLGate.mysqlError(stderr), "ERROR 1054 (42S22): Unknown column 'x' in 'SELECT'")
        XCTAssertTrue(SQLGate.mysqlError(stderr, keepLine: true).contains("at line 5"), "dökümde satır numarası gerekli")
        XCTAssertEqual(SQLGate.mysqlError("mysql: Deprecated program name. x\nbaşka bir sorun\n"), "başka bir sorun")
    }

    /// Veritabanı araçları SQL'i komut satırına YAZMAMALI — bütün sorun oradan geliyordu.
    func testMCPDatabaseTools_NeverPutSQLOnTheClientCommandLine() throws {
        let kaynak = try XCTUnwrap(appSourceFiles().first { $0.path.hasSuffix("/MCPServer.swift") }?.text)
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        XCTAssertNil(kaynak.range(of: #""(mysql|mariadb) -|-N -e |2>/dev/null \|\| mysql "#, options: .regularExpression),
                     "mysql istemcisi yalnızca MySQLClient üzerinden, standart girdiyle çalıştırılmalı")
        let istemci = try XCTUnwrap(appSourceFiles().first { $0.path.hasSuffix("/MySQLClient.swift") }?.text)
        XCTAssertTrue(istemci.contains("\"--batch\", \"--binary-mode\"") && istemci.contains("+ Self.plainOutput"))
        XCTAssertTrue(istemci.contains("--default-character-set=utf8mb4"))

        // Veritabanı sekmesindeki geri yükleme de: `.sql` içindeki `\\!` satırı kabuk komutudur.
        let sekme = try XCTUnwrap(appSourceFiles().first { $0.path.hasSuffix("/DatabaseTabView.swift") }?.text)
        XCTAssertTrue(sekme.contains("--binary-mode \\(shSingleQuote(target)) < \\(inFile)"))
    }

    /// Tire serbest (arayüz `my-shop` oluşturabiliyor), BAŞTA değil: seçenek sanılırdı.
    func testMCPIdentifier_AllowsAHyphenButNotFirst() {
        for ad in ["shop", "my-shop", "_x", "2026_yedek", "a-b-c"] { XCTAssertTrue(MCPServer.isSafeIdentifier(ad), ad) }
        for ad in ["", "-shop", "--help", "a b", "a`b", "a'b", "a;b", "shop\n", "mağaza", "a/b"] {
            XCTAssertFalse(MCPServer.isSafeIdentifier(ad), ad)
        }
    }

    // MARK: - Shell: metin sınırı

    /// Alt sürece giden ve ondan gelen metin bozulmamalı. `Process` ARGÜMANI ayrıştırır, standart
    /// girdi ayrıştırmaz; bozuk tek bir bayt da çıktının tamamını sildirmemeli.
    func testShell_KeepsTextIntactInBothDirections() {
        let metin = "Şişli Işık Ğöçü 🚀\n\n"
        let r = Shell.run("/bin/cat", timeout: 10, input: .data(Data(metin.utf8)), trim: false)
        XCTAssertEqual(Array(r.output.utf8), Array(metin.utf8))
        XCTAssertEqual(Shell.run("/bin/cat", timeout: 10, input: .data(Data(metin.utf8))).output, "Şişli Işık Ğöçü 🚀")

        let bozuk = Shell.run("/usr/bin/printf", arguments: ["bir\\n\\376iki\\n"], timeout: 10)
        XCTAssertEqual(bozuk.output, "bir\n\u{FFFD}iki")
        XCTAssertEqual(Shell.run("/usr/bin/printf", arguments: ["\\376iki"]).output, "\u{FFFD}iki")
        XCTAssertFalse(Shell.run("/bin/cat", timeout: 10, input: .file("/yok/boyle/dosya")).isSuccess)
    }

    /// Milyonlarca satırlık bir sonuç belleğe çekilmemeli: sınırda süreç durur, gelen TAM satırlar
    /// başarıyla döner. Tek büyük satır ise kesilmiş sayılmaz.
    func testShell_StopsTheProcessAtTheOutputLimit() {
        let satir = Shell.run("/usr/bin/yes", timeout: 20, trim: false, limit: .init(lines: 5, bytes: 1_000_000_000))
        XCTAssertTrue(satir.isSuccess && satir.isCut && !satir.isTimeout)
        XCTAssertTrue(satir.output.hasPrefix("y\ny\ny\ny\ny\n") && satir.output.hasSuffix("y\n"))

        let bayt = Shell.run("/usr/bin/yes", arguments: ["0123456789"], timeout: 20, trim: false,
                             limit: .init(lines: .max, bytes: 100_000))
        XCTAssertTrue(bayt.isCut && bayt.output.utf8.count < 400_000 && bayt.output.hasSuffix("9\n"))

        let tek = Shell.run("/bin/sh", arguments: ["-c", "echo ad; head -c 300000 /dev/zero | tr '\\0' x; echo"],
                            timeout: 20, trim: false, limit: .init(lines: 102, bytes: 1_000))
        XCTAssertFalse(tek.isCut, "tek satırlık sonuç eksiksizdir")
        XCTAssertEqual(tek.output.utf8.count, 300_004)

        let hata = Shell.run("/bin/sh", arguments: ["-c", "echo a; exit 3"], timeout: 20, limit: .init(lines: 9, bytes: 9))
        XCTAssertEqual(hata.exitCode, 3, "sınıra ulaşılmadıysa çıkış kodu korunmalı")
    }

    /// Finder'dan açılan uygulamanın ortamında dil yoktur; alt süreçler latin1/C varsayar.
    func testShellEnvironment_AlwaysCarriesAUTF8Locale() {
        let env = Shell.shellEnv
        XCTAssertNotNil(env["LANG"] ?? env["LC_ALL"] ?? env["LC_CTYPE"])
    }

    // MARK: - Redis INFO ayrıştırma

    /// Gerçek `redis-cli INFO` çıktısından alınmış örnek (Redis 8.8).
    private var redisInfoSample: String {
        """
        # Server
        redis_version:8.8.0
        uptime_in_seconds:3725

        # Clients
        connected_clients:1

        # Memory
        used_memory_human:881.94K
        used_memory_peak_human:882.25K
        maxmemory_human:0B

        # Stats
        total_commands_processed:1420
        expired_keys:3
        evicted_keys:0
        keyspace_hits:75
        keyspace_misses:25

        # Keyspace
        db0:keys=2,expires=2,avg_ttl=0,subexpiry=0
        db3:keys=10,expires=0,avg_ttl=0
        """
    }

    func testRedisStats_ParsesRealInfoOutput() {
        let s = RedisStats.parse(redisInfoSample)
        XCTAssertEqual(s.version, "8.8.0")
        XCTAssertEqual(s.uptimeSeconds, 3725)
        XCTAssertEqual(s.connectedClients, 1)
        XCTAssertEqual(s.usedMemory, "881.94K")
        XCTAssertEqual(s.commandsProcessed, 1420)
        // Keyspace: db numarası, anahtar ve expires ayrı ayrı okunmalı
        XCTAssertEqual(s.keyspace.map(\.db), [0, 3])
        XCTAssertEqual(s.keyspace.map(\.keys), [2, 10])
        XCTAssertEqual(s.keyspace.map(\.expires), [2, 0])
        XCTAssertEqual(s.totalKeys, 12)
    }

    /// İsabet oranı hiç istek yokken "%0" değil, "veri yok" olmalı.
    func testRedisStats_HitRateIsNilWithoutTraffic() {
        let bos = RedisStats.parse("keyspace_hits:0\nkeyspace_misses:0")
        XCTAssertNil(bos.hitRate, "0/0 için oran hesaplanmamalı")

        let s = RedisStats.parse(redisInfoSample)
        XCTAssertEqual(s.hitRate ?? 0, 0.75, accuracy: 0.001)
    }

    /// Bölüm başlıkları, boş satırlar ve bilinmeyen alanlar ayrıştırmayı bozmamalı.
    func testRedisStats_IgnoresHeadersAndUnknownFields() {
        let s = RedisStats.parse("""
        # Server

        redis_version:7.0.0
        gelecekte_eklenen_alan:42
        bozuk_satir_iki_nokta_yok
        db1:keys=5,expires=1,avg_ttl=0
        """)
        XCTAssertEqual(s.version, "7.0.0")
        XCTAssertEqual(s.totalKeys, 5)
        XCTAssertNil(s.connectedClients)
    }

    /// maxmemory 0 → sınırsız. Geliştirme makinesinde olağan durum.
    func testRedisStats_UnlimitedMemory() {
        XCTAssertTrue(RedisStats.parse("maxmemory_human:0B").isMemoryUnlimited)
        XCTAssertFalse(RedisStats.parse("maxmemory_human:512.00M").isMemoryUnlimited)
    }

    func testRedisStats_FormatsUptime() {
        XCTAssertEqual(RedisStats.formatUptime(45), "45sn")
        XCTAssertEqual(RedisStats.formatUptime(600), "10dk")
        XCTAssertEqual(RedisStats.formatUptime(3725), "1s 2dk")
        XCTAssertEqual(RedisStats.formatUptime(90000), "1g 1s")
    }

    // MARK: - Sürüm karşılaştırma (UpdateChecker)

    /// Etiketten sürüm çıkarma: GitHub etiketleri "v1.1" biçiminde, release adı
    /// "BRAMPP 1.1" olabiliyor. İkisi de aynı sayıya inmeli.
    func testUpdateChecker_NormalizesTags() {
        XCTAssertEqual(UpdateChecker.normalize("v1.1"), "1.1")
        XCTAssertEqual(UpdateChecker.normalize("V2.0.3"), "2.0.3")
        XCTAssertEqual(UpdateChecker.normalize("BRAMPP 1.1"), "1.1")
        XCTAssertEqual(UpdateChecker.normalize("  v1.2  "), "1.2")
        XCTAssertEqual(UpdateChecker.normalize("release-3.4.5"), "3.4.5")
        XCTAssertEqual(UpdateChecker.normalize("sürüm yok"), "")
    }

    /// ASIL TUZAK: dizgi karşılaştırması "1.10" < "1.9" der. Sayısal olmalı.
    func testUpdateChecker_ComparesNumericallyNotLexically() {
        XCTAssertTrue(UpdateChecker.isNewer("1.10", than: "1.9"),
                      "1.10 > 1.9 olmalı — dizgi karşılaştırması burada yanılır")
        XCTAssertTrue(UpdateChecker.isNewer("2.0", than: "1.99"))
        XCTAssertTrue(UpdateChecker.isNewer("1.1.1", than: "1.1"))
        XCTAssertFalse(UpdateChecker.isNewer("1.9", than: "1.10"))
        XCTAssertFalse(UpdateChecker.isNewer("1.1", than: "1.1"))
        // Eksik bileşen 0 sayılır: "1.2" ile "1.2.0" eşit
        XCTAssertFalse(UpdateChecker.isNewer("1.2", than: "1.2.0"))
        XCTAssertFalse(UpdateChecker.isNewer("1.2.0", than: "1.2"))
    }

    /// **Yedek yol yalnızca BU platformun yayınlarını okumalı.**
    ///
    /// GitHub'ın "en son yayın" kavramı depo geneli ve ürün körü: taslak olmayan, ön
    /// sürüm olmayan, en yeni tarihli. Depo tek ürün taşıdığı sürece doğru yanıttı.
    /// Windows aynı depodan yayınlandığı an `windows/1.0` dönmeye başlar ve macOS
    /// istemcisi manifest okunamadığında BAŞKA BİR PLATFORMUN sürümünü okur — uygulama
    /// içi indirme kapanır, kullanıcı `.msi` gösteren bir sayfaya gider.
    ///
    /// Ön ek şeması: macOS çıplak `v2.05`, Windows `windows/1.0`, Linux `linux/1.0`.
    func testUpdateChecker_IgnoresOtherPlatformsReleases() {
        for tag in ["v1.1", "v2.05", "v2.10", "v3.0.0"] {
            XCTAssertTrue(UpdateChecker.isThisPlatformTag(tag), "\(tag) macOS etiketi")
        }
        for tag in ["windows/1.0", "windows-v1.0", "linux/1.0", "v", "vNext", "1.0", ""] {
            XCTAssertFalse(UpdateChecker.isThisPlatformTag(tag),
                           "\(tag) macOS etiketi DEĞİL — okunursa yanlış platformun "
                         + "sürümü macOS kullanıcısına gösterilir")
        }
    }

    /// **2.0'dan sonra iki haneli merdiven: 2.01 … 2.09, 2.10, 2.11.**
    ///
    /// Sürüm 1.9'dan 2.0'a geçti ve sonrası iki haneli sayaç olarak sürüyor. Bu
    /// merdivenin sayısal karşılaştırmayla artan kaldığı burada sabitlenir —
    /// "2.09'dan sonra ne gelecek" sorusunun yanıtı 2.10'dur ve testi bu söyler.
    func testVersionLadder_TwoDigitMinorStaysMonotonic() {
        let ladder = ["2.0", "2.01", "2.02", "2.03", "2.04", "2.05",
                      "2.06", "2.07", "2.08", "2.09", "2.10", "2.11", "2.20", "3.0"]
        for (i, newer) in ladder.enumerated().dropFirst() {
            let older = ladder[i - 1]
            XCTAssertTrue(UpdateChecker.isNewer(newer, than: older),
                          "\(newer), \(older) sürümünden yeni sayılmalı")
            XCTAssertFalse(UpdateChecker.isNewer(older, than: newer),
                           "\(older), \(newer) sürümünden yeni SAYILMAMALI")
        }
    }

    /// **"2.1" YAYINLANAMAZ — 2.01 ile aynı sayıya çözülür.**
    ///
    /// Karşılaştırma bileşenleri sayıya çevirir, yani "01" ile "1" ayırt edilemez.
    /// İki haneli sayaca geçildikten sonra tek haneli bir ara sürüm yazmak sessiz
    /// ve tam bir teslimat kaybı olurdu: 2.02 ve sonrasındaki hiç kimseye
    /// "yeni sürüm var" denmez, hata da verilmez — güncelleme sadece hiç gelmez.
    /// Onuncu ara sürümün adı **2.10**'dur.
    ///
    /// Test davranışı DÜZELTMEZ, sınırı yazıya geçirir: burada `isNewer`ı "01" ile
    /// "1"i ayıracak şekilde değiştirmek, sayısal karşılaştırmanın kendisini
    /// (1.10 > 1.9) bozardı — asıl tuzak oydu.
    func testVersionLadder_SingleDigitMinorCollidesAndMustNotBePublished() {
        XCTAssertFalse(UpdateChecker.isNewer("2.1", than: "2.01"),
                       "2.1 ile 2.01 aynı sayıdır — 2.1 yayınlanırsa güncelleme hiç ulaşmaz")
        XCTAssertFalse(UpdateChecker.isNewer("2.01", than: "2.1"))
        // Ve asıl zarar: 2.09'daki kullanıcı için "2.1" GERİ adımdır.
        XCTAssertFalse(UpdateChecker.isNewer("2.1", than: "2.09"),
                       "2.09'dan sonra gelen sürümün adı 2.10 olmalı, 2.1 değil")
        XCTAssertTrue(UpdateChecker.isNewer("2.10", than: "2.09"))
    }

    /// **Üçlü semver'e geçilecekse ilk güvenli değer `2.4.0`.**
    ///
    /// İki haneli sayaç `2.03`'e kadar geldi ve `[2, 3]` diye çözülüyor. Üçlüye geçmek
    /// akla yatkın görünüyor ama ilk üç aday DAHA ESKİ sayılır: `2.1.0 → [2,1,0]`,
    /// `2.2.0 → [2,2,0]`, `2.3.0 → [2,3,0]` — üçü de `[2,3]`'ten büyük değil. Yani
    /// `2.1.0` yayınlansaydı kurulu herkes süresiz olarak "güncelsiniz" görürdü; hiçbir
    /// yerde hata çıkmaz, güncelleme sadece hiç ulaşmaz.
    ///
    /// Test şemayı DEĞİŞTİRMİYOR — `2.04`, `2.05` diye sürmek tamamen geçerli ve
    /// yukarıdaki merdiven testi onu zaten koruyor. Buradaki sınır yalnızca "üçlüye
    /// geçersek nereden başlamalıyız" sorusunun yanıtını sabitliyor.
    func testVersionLadder_FirstSafeSemverAfterTwoDigitCounterIs240() {
        for stillborn in ["2.1.0", "2.2.0", "2.3.0"] {
            XCTAssertFalse(UpdateChecker.isNewer(stillborn, than: "2.03"),
                           "\(stillborn), 2.03'ten yeni SAYILMAZ — yayınlanırsa güncelleme ulaşmaz")
        }
        XCTAssertTrue(UpdateChecker.isNewer("2.4.0", than: "2.03"),
                      "2.4.0 üçlüye geçişin ilk güvenli değeri olmalı")
        // Ve geçildikten sonra üçlü merdiven kendi içinde tutarlı kalmalı.
        for (newer, older) in [("2.4.1", "2.4.0"), ("2.5.0", "2.4.9"), ("3.0.0", "2.99.9")] {
            XCTAssertTrue(UpdateChecker.isNewer(newer, than: older), "\(newer) > \(older)")
        }
    }

    /// Uçtan uca: yayındaki etiketle mevcut sürüm karşılaştırıldığında
    /// "güncelleme yok" çıkmalı (ikisi de aynı sürüm serisinden).
    func testUpdateChecker_SameVersionIsNotAnUpdate() {
        let tag = UpdateChecker.normalize("v1.1")
        XCTAssertFalse(UpdateChecker.isNewer(tag, than: UpdateChecker.normalize("1.1")))
        XCTAssertTrue(UpdateChecker.isNewer(UpdateChecker.normalize("v1.2"),
                                            than: UpdateChecker.normalize("1.1")))
    }

    // MARK: - Açılışta bildirim kararı (UpdateChecker.decide)

    /// Kısayol: testlerin okunur kalması için varsayılanlı sarmalayıcı.
    private func decide(current: String = "1.5", latest: String = "1.6",
                        skipped: String = "", snooze: Date = .distantPast,
                        mandatory: Bool = false, blocked: Bool = false,
                        now: Date = Date(timeIntervalSince1970: 1_000_000)
    ) -> UpdateChecker.PromptDecision {
        UpdateChecker.decide(current: current, latest: latest,
                             skippedVersion: skipped, snoozeUntil: snooze,
                             mandatory: mandatory, blockedCurrent: blocked, now: now)
    }

    func testUpdatePrompt_ShowsWhenNewerAndNothingSuppressesIt() {
        XCTAssertEqual(decide(), .show)
    }

    func testUpdatePrompt_NoNewerVersionIsNotShown() {
        XCTAssertEqual(decide(current: "1.6", latest: "1.6"), .upToDate)
        // 1.10 > 1.9 — saf dizgi karşılaştırması burada "upToDate" derdi
        XCTAssertEqual(decide(current: "1.9", latest: "1.10"), .show)
    }

    /// "Bu sürümü atla" TAM sürüme bağlıdır.
    func testUpdatePrompt_SkipMatchesExactVersionOnly() {
        XCTAssertEqual(decide(latest: "1.6", skipped: "1.6"), .skippedVersion)
        // Elle düzenlenmiş settings.json "v1.6" yazmış olabilir → yine eşleşmeli
        XCTAssertEqual(decide(latest: "1.6", skipped: "v1.6"), .skippedVersion)
    }

    /// ATLAMA İLERİ TAŞINMAZ: 1.6 atlandıysa 1.7 yine sorulur. Naif bir
    /// "atlanan varsa sus" mantığı bu testte kalır.
    func testUpdatePrompt_SkipDoesNotCarryToANewerVersion() {
        XCTAssertEqual(decide(current: "1.5", latest: "1.7", skipped: "1.6"), .show)
    }

    func testUpdatePrompt_ActiveSnoozeSuppresses_ExpiredDoesNot() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(decide(snooze: now.addingTimeInterval(3600), now: now), .snoozed)
        XCTAssertEqual(decide(snooze: now.addingTimeInterval(-1), now: now), .show)
        // Sınır anı: erteleme bitiş ANINDA artık susturmaz
        XCTAssertEqual(decide(snooze: now, now: now), .show)
    }

    /// ERTELEME, ARAYA YENİ BİR SÜRÜM GİRDİ DİYE BOZULMAZ. "Bir hafta sessizlik"
    /// sözünü her yayının delmesi denetimi yalana çevirirdi.
    func testUpdatePrompt_SnoozeSurvivesANewerRelease() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(decide(current: "1.5", latest: "9.9",
                              snooze: now.addingTimeInterval(86_400), now: now), .snoozed)
    }

    /// Zorunlu güncelleme atlamayı da ertelemeyi de deler.
    func testUpdatePrompt_MandatoryPiercesSkipAndSnooze() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(decide(latest: "1.6", skipped: "1.6", mandatory: true, now: now), .show)
        XCTAssertEqual(decide(snooze: now.addingTimeInterval(86_400),
                              mandatory: true, now: now), .show)
    }

    /// Kurulu sürüm SORUNLU işaretlenmişse uyarı susturulamaz
    /// (spec/update-manifest.md: "blockedVersions outranks mandatory").
    func testUpdatePrompt_BlockedCurrentPiercesEverything() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(decide(latest: "1.6", skipped: "1.6",
                              snooze: now.addingTimeInterval(86_400),
                              blocked: true, now: now), .show)
    }

    /// Bayat bir erteleme ile taze bir atlama çakışırsa sonuç DETERMİNİSTİK
    /// olarak "atlandı" olmalı — daha açık kullanıcı iradesi odur.
    func testUpdatePrompt_SkipBeatsStaleSnooze() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(decide(latest: "1.6", skipped: "1.6",
                              snooze: now.addingTimeInterval(86_400), now: now),
                       .skippedVersion)
    }

    // MARK: - UpdateVerifier: indirme adresi güveni

    func testUpdateVerifier_TrustsOnlyTheExpectedReleaseAddresses() {
        // docs/updates/macos/stable.json içindeki GERÇEK varlık adresi
        XCTAssertTrue(UpdateVerifier.isTrustedReleaseURL(
            URL(string: "https://github.com/macitkaraca/brampp/releases/download/v1.4/BRAMPP-1.4.dmg")))
        // Yönlendirmenin indiği CDN
        XCTAssertTrue(UpdateVerifier.isTrustedReleaseURL(
            URL(string: "https://objects.githubusercontent.com/github-production-release-asset/x")))
    }

    func testUpdateVerifier_RejectsLookalikeAndInsecureAddresses() {
        let bad = [
            // http — şifresiz
            "http://github.com/macitkaraca/brampp/releases/download/v1.4/BRAMPP-1.4.dmg",
            // sonek eşleşmesi kullanılsaydı GEÇERDİ
            "https://evilgithub.com/macitkaraca/brampp/releases/download/v1.4/BRAMPP-1.4.dmg",
            // alt alan adı hilesi
            "https://github.com.attacker.net/macitkaraca/brampp/releases/download/v1.4/x.dmg",
            // doğru alan, BAŞKA depo
            "https://github.com/someoneelse/repo/releases/download/v1/x.dmg",
            // doğru alan, yayın varlığı olmayan yol
            "https://github.com/macitkaraca/brampp/blob/main/x.dmg",
            // kullanıcı-bilgisi hilesi: gerçek ana bilgisayar evil.example
            "https://github.com@evil.example/macitkaraca/brampp/releases/download/v1/x.dmg"
        ]
        for s in bad {
            XCTAssertFalse(UpdateVerifier.isTrustedReleaseURL(URL(string: s)),
                           "güvenilmemeli: \(s)")
        }
        XCTAssertFalse(UpdateVerifier.isTrustedReleaseURL(nil))
    }

    /// **YOL GEZİNMESİ.** `URL.path` yolu NORMALLEŞTİRMEZ; `hasPrefix` denetimi
    /// `.../releases/download/../../../someoneelse/repo/x.dmg` adresini geçirirdi
    /// oysa sunucu onu bambaşka bir depoya çözer. Tek başına sömürülebilir değil
    /// (sha256/codesign/Team ID/spctl kapıları duruyor) ama bu fonksiyon tam olarak
    /// "beklenen yayın varlığı mı" kapısıdır — dört kapıyı üçe indiremez.
    func testUpdateVerifier_RejectsPathTraversalInReleaseURLs() {
        let traversal = [
            "https://github.com/macitkaraca/brampp/releases/download/../../../someoneelse/repo/x.dmg",
            "https://github.com/macitkaraca/brampp/releases/download/v1.4/../../../../x.dmg",
            "https://github.com/macitkaraca/brampp/releases/download/v1.4/..%2F..%2Fx.dmg"
        ]
        for s in traversal {
            XCTAssertFalse(UpdateVerifier.isTrustedReleaseURL(URL(string: s)),
                           "yol gezinmesi geçmemeli: \(s)")
        }
        // Normalleştirmenin DOĞRU adresi bozmadığı da doğrulanır
        XCTAssertTrue(UpdateVerifier.isTrustedReleaseURL(
            URL(string: "https://github.com/macitkaraca/brampp/releases/download/v1.5/BRAMPP-1.5.dmg")))
    }

    /// İNMEMİŞ bir dosya için "indirilen dosya silindi" denmez. `.checksumMismatch`
    /// bu durumun nöbetçisi olarak kullanılıyordu; kendi nedeni var.
    func testUpdateVerifier_MissingChecksumHasItsOwnReason() {
        XCTAssertEqual(UpdateVerifier.Failure.noChecksum.messageKey, "upd.fail.noHash")
        XCTAssertNotEqual(UpdateVerifier.Failure.noChecksum.messageKey,
                          UpdateVerifier.Failure.checksumMismatch.messageKey)
    }

    // MARK: - Hazırlık dizini KOŞU BAŞINA türetilir (PathConfig)

    /// **Dizin sürümden türetilirse aynı sürümün iki koşusu ÇAKIŞIR** — ve kurucu
    /// bunu ancak "yeni koşu öncekinin bitmesini beklesin" diyerek önleyebiliyordu.
    /// O bekleyiş `_ = await previous?.value` idi; `Task<Void, Never>.value` bekleyenin
    /// iptalini dinlemediği için bitmeyen bir koşu kurucuyu OTURUM BOYUNCA kilitliyordu:
    /// aşama `.verifying`de donuyor, "Durdur" işe yaramış görünüyor ve sonraki her
    /// "İndir ve doğrula" tıklaması hiçbir şey yapmıyordu.
    ///
    /// Bu testin koruduğu değişmez: AYNI sürüm, FARKLI koşu ⇒ FARKLI dizin.
    /// Sağlanıyorsa beklemeye gerek kalmaz.
    func testPathConfig_StagingDirectoryIsPerRunNotPerVersion() {
        let first  = PathConfig.updateStagingName(version: "1.6", run: 1)
        let second = PathConfig.updateStagingName(version: "1.6", run: 2)
        XCTAssertNotEqual(first, second, "aynı sürümün iki koşusu aynı dizini PAYLAŞAMAZ")

        // Sürüm adın içinde kalır: kullanıcı `updates/` içine baktığında ne olduğunu
        // görebilmeli ve prune adı ayrıştırmadan çalışabilmeli.
        XCTAssertTrue(first.hasPrefix("1.6"))
        XCTAssertEqual(first, "1.6-1")
        XCTAssertEqual(second, "1.6-2")

        // Tam yol `updates/` altında kalır — ve yola ".." sokulamaz.
        XCTAssertEqual(PathConfig.updateStaging(version: "1.6", run: 3),
                       "\(PathConfig.updates)/1.6-3")
        XCTAssertEqual(PathConfig.updateStaging(name: first), "\(PathConfig.updates)/1.6-1")
        XCTAssertFalse(PathConfig.updateStaging(version: "1.6", run: 3).contains(".."))
    }

    // MARK: - Hazırlık dizini temizliği (UpdateInstaller.pruneOldStaging)

    /// Doğrulanan disk kalıbı kullanıcı kurana kadar durur — ve kullanıcı
    /// KURMAYABİLİR. Yalnızca aynı sürümün dizinini temizlemek, her yayında ~60 MB'ı
    /// kullanıcının varlığından habersiz olduğu bir dizinde bırakıyordu.
    /// `names` verildiğinde diske DOKUNULMAZ — bu yüzden test edilebilir.
    func testUpdateInstaller_PrunesEveryStagingDirectoryButTheCurrentRun() {
        let onDisk = ["1.3-1", "1.4-1", "1.5-2", ".DS_Store"]
        XCTAssertEqual(Set(UpdateInstaller.pruneOldStaging(keeping: ["1.5-2"], names: onDisk)),
                       ["1.3-1", "1.4-1"])
        // Açılışta hiçbiri korunmaz: bekleyen bir kurulum yoktur, hepsi bayattır
        XCTAssertEqual(Set(UpdateInstaller.pruneOldStaging(keeping: [], names: onDisk)),
                       ["1.3-1", "1.4-1", "1.5-2"])
        // Gizli girdiler hiçbir hâlde silinmez
        XCTAssertFalse(UpdateInstaller.pruneOldStaging(keeping: [], names: onDisk).contains(".DS_Store"))
    }

    /// **KORUNAN, TEK BİR AD DEĞİL YAŞAYAN KOŞULARIN TAMAMIDIR.**
    ///
    /// Yeni koşu artık öncekinin bitmesini beklemiyor, yani bir koşu inerken ondan
    /// önce başlamış bir koşu hâlâ sarılıp çözülüyor olabilir. Prune yalnızca "şu anki"
    /// dizini korusaydı, yeni koşu yanı başındaki koşunun dosyasını silerdi — koşu
    /// başına dizine geçerken ortadan kaldırdığımız hatanın TIPATIP aynısı, iki kırmızı
    /// hata ve sıfır indirme.
    func testUpdateInstaller_PruneKeepsEveryLiveRunNotJustTheNewest() {
        // 1.6'nın 4. koşusu inerken 3. koşu hâlâ çözülüyor; 1.5'ten kalıntı var.
        let onDisk = ["1.5-1", "1.6-3", "1.6-4"]
        let live: Set<String> = ["1.6-3", "1.6-4"]

        let removed = Set(UpdateInstaller.pruneOldStaging(keeping: live, names: onDisk))
        XCTAssertEqual(removed, ["1.5-1"])
        XCTAssertFalse(removed.contains("1.6-3"), "yan yana koşan bir işin dizini SİLİNEMEZ")
        XCTAssertFalse(removed.contains("1.6-4"))

        // Aynı SÜRÜMÜN başka bir koşusu "aynı sürüm" diye korunmaz: kimlik dizin ADIDIR.
        XCTAssertEqual(Set(UpdateInstaller.pruneOldStaging(keeping: ["1.6-4"], names: onDisk)),
                       ["1.5-1", "1.6-3"])
    }

    // MARK: - "Sağlama yayınlanmamış" şeridi (UpdatePromptView)

    /// Testler için yayın bilgisi üretir; yalnızca ilgilenilen alanlar verilir.
    private func release(sha256: String?,
                         requiredOS: String? = nil,
                         blockedCurrent: Bool = false) -> UpdateChecker.ReleaseInfo {
        UpdateChecker.ReleaseInfo(
            version: "1.6",
            tag: "v1.6",
            pageURL: URL(string: "https://github.com/macitkaraca/brampp/releases/tag/v1.6")!,
            notes: "",
            assetURL: URL(string: "https://github.com/macitkaraca/brampp/releases/download/v1.6/BRAMPP-1.6.dmg"),
            sha256: sha256,
            mandatory: false,
            blockedCurrent: blockedCurrent,
            channel: "stable",
            publishedAt: nil,
            manifestBacked: true,
            requiredOS: requiredOS)
    }

    /// **"Doğrulanabilir sağlama yayınlanmamış" YALAN OLMAMALI.**
    ///
    /// Şerit yalnızca `sha256 == nil`e bakıyordu; oysa `sha256`, indirmeyi KAPATMANIN
    /// da yolu: `minimumOS` bu makineye yetmediğinde ve kurulu sürüm engellendiğinde de
    /// nil'lenir. macOS 14'teki kullanıcı, 15.0 isteyen PEKÂLÂ sağlaması yayınlanmış bir
    /// yayın için hem "macOS 15.0 gerekiyor" hem "sağlama yok" görüyordu — ikincisi
    /// yanlış ve gerçek nedeni gölgeliyor.
    func testUpdatePromptView_NoChecksumStripOnlyWhenTheChecksumIsTrulyAbsent() {
        // Manifest okunamadı / bu mimari için giriş yok → şerit DOĞRU
        XCTAssertTrue(UpdatePromptView.showsNoChecksumNotice(release(sha256: nil)))

        // macOS yetmiyor: sağlama YAYINLANMIŞTIR, yalnızca indirme kapalıdır
        XCTAssertFalse(UpdatePromptView.showsNoChecksumNotice(
            release(sha256: nil, requiredOS: "15.0")))

        // Kurulu sürüm `blockedVersions` listesinde: neden yine sağlamanın yokluğu değil
        XCTAssertFalse(UpdatePromptView.showsNoChecksumNotice(
            release(sha256: nil, blockedCurrent: true)))

        // Sağlama varsa şerit zaten hiç çıkmaz — hangi durumda olursa olsun
        XCTAssertFalse(UpdatePromptView.showsNoChecksumNotice(release(sha256: String(repeating: "a", count: 64))))
        XCTAssertFalse(UpdatePromptView.showsNoChecksumNotice(
            release(sha256: String(repeating: "a", count: 64), requiredOS: "15.0")))
    }

    // MARK: - UpdateVerifier: codesign / spctl çıktı ayrıştırma

    /// `codesign -dv --verbose=4` çıktısından yakalanmış gerçek biçim.
    private let codesignBlock = """
    Executable=/Volumes/BRAMPP/BRAMPP.app/Contents/MacOS/BRAMPP
    Identifier=com.karaca.BRAMPP
    Format=app bundle with Mach-O universal (arm64)
    CodeDirectory v=20500 size=1234 flags=0x10000(runtime) hashes=30+7
    Signature size=9000
    Authority=Developer ID Application: Macit Karaca (AB12CD34EF)
    Authority=Developer ID Certification Authority
    Authority=Apple Root CA
    TeamIdentifier=AB12CD34EF
    Sealed Resources version=2 rules=13 files=42
    """

    func testUpdateVerifier_ExtractsTeamIdentifier() {
        XCTAssertEqual(UpdateVerifier.teamIdentifier(inCodesignOutput: codesignBlock), "AB12CD34EF")
        XCTAssertEqual(UpdateVerifier.authorities(inCodesignOutput: codesignBlock).first,
                       "Developer ID Application: Macit Karaca (AB12CD34EF)")
        XCTAssertEqual(UpdateVerifier.authorities(inCodesignOutput: codesignBlock).count, 3)
    }

    /// İmzasız/ad-hoc paketlerde `codesign` harfi harfine "not set" yazar. Bunu bir
    /// kimlik saymak, iki imzasız paketi "aynı geliştirici" ilan etmek olurdu.
    func testUpdateVerifier_NotSetTeamIdentifierIsNil() {
        XCTAssertNil(UpdateVerifier.teamIdentifier(inCodesignOutput: "TeamIdentifier=not set"))
        XCTAssertNil(UpdateVerifier.teamIdentifier(inCodesignOutput: "TeamIdentifier="))
        XCTAssertNil(UpdateVerifier.teamIdentifier(inCodesignOutput: "Identifier=com.karaca.BRAMPP"))
    }

    func testUpdateVerifier_CodesignVerdictComesFromExitCodeOnly() {
        XCTAssertTrue(UpdateVerifier.isCodesignVerified(exitCode: 0, stderr: "x: valid on disk"))
        XCTAssertFalse(UpdateVerifier.isCodesignVerified(exitCode: 1, stderr: "x: valid on disk"))
        XCTAssertFalse(UpdateVerifier.isCodesignVerified(exitCode: -1, stderr: ""))
    }

    /// İŞİN KALBİ: `spctl` çıkış kodu 0 OLSA BİLE, noter onayı görülmeden kabul yok.
    /// Yalnızca çıkış koduna bakan naif bir denetim bu testte kalır.
    func testUpdateVerifier_UnnotarizedIsRejectedEvenWithExitCodeZero() {
        let notarized = "/Volumes/BRAMPP/BRAMPP.app: accepted\nsource=Notarized Developer ID\norigin=Developer ID Application: Macit Karaca (AB12CD34EF)"
        let unnotarized = "/Volumes/BRAMPP/BRAMPP.app: accepted\nsource=Unnotarized Developer ID\norigin=Developer ID Application: Macit Karaca (AB12CD34EF)"
        let plainDevID = "/Volumes/BRAMPP/BRAMPP.app: accepted\nsource=Developer ID"

        XCTAssertTrue(UpdateVerifier.isNotarizedAccepted(exitCode: 0, output: notarized))
        XCTAssertFalse(UpdateVerifier.isNotarizedAccepted(exitCode: 0, output: unnotarized))
        XCTAssertFalse(UpdateVerifier.isNotarizedAccepted(exitCode: 0, output: plainDevID))
        // Reddedilen paket
        XCTAssertFalse(UpdateVerifier.isNotarizedAccepted(exitCode: 3, output: notarized))
    }

    func testUpdateVerifier_ChecksumComparison() {
        let a = String(repeating: "a", count: 64)
        XCTAssertTrue(UpdateVerifier.checksumsMatch(a, a.uppercased()))
        XCTAssertTrue(UpdateVerifier.checksumsMatch("  \(a)\n", a))
        XCTAssertFalse(UpdateVerifier.checksumsMatch(a, String(repeating: "b", count: 64)))
        // Yanlış uzunluk (kırpılmış çıktı) kabul edilmez
        XCTAssertFalse(UpdateVerifier.checksumsMatch(String(a.dropLast()), String(a.dropLast())))
        // BOŞ–BOŞ EŞİT SAYILMAZ: eksik alan yüzünden doğrulamanın sessizce geçmesi,
        // bu fonksiyonun engellemek için var olduğu tek şeydir.
        XCTAssertFalse(UpdateVerifier.checksumsMatch("", ""))
        // Onaltılık olmayan karakter
        XCTAssertFalse(UpdateVerifier.checksumsMatch(String(repeating: "z", count: 64),
                                                     String(repeating: "z", count: 64)))
    }

    // MARK: - UpdateManifest çözümleme

    /// docs/updates/macos/stable.json ile birebir aynı şekil.
    private let macManifestJSON = """
    {
      "version": "1.4",
      "channel": "stable",
      "published": "2026-08-10",
      "release": "https://github.com/macitkaraca/brampp/releases/tag/v1.4",
      "minimumOS": "14.0",
      "mandatory": false,
      "blockedVersions": ["1.2"],
      "downloads": {
        "arm64": {
          "url": "https://github.com/macitkaraca/brampp/releases/download/v1.4/BRAMPP-1.4.dmg",
          "sha256": "6d9079fb353c8bc0fb202b2acce1d16c3c9a0a3e765ca46ee05c2ca9c77e03aa"
        }
      }
    }
    """

    func testUpdateManifest_ParsesTheRealMacOSShape() throws {
        let m = try XCTUnwrap(UpdateManifest.parse(Data(macManifestJSON.utf8)))
        XCTAssertEqual(m.version, "1.4")
        XCTAssertEqual(m.channel, "stable")
        XCTAssertFalse(m.isMandatory)
        let dl = try XCTUnwrap(m.download(forArch: "arm64"))
        XCTAssertEqual(dl.sha256?.count, 64)
        XCTAssertTrue(UpdateVerifier.isTrustedReleaseURL(dl.assetURL))
        // Intel'de giriş YOK → nil, çökme değil
        XCTAssertNil(m.download(forArch: "x86_64"))
        // blockedVersions normalize edilerek karşılaştırılır
        XCTAssertTrue(m.isBlocked("v1.2"))
        XCTAssertFalse(m.isBlocked("1.3"))
        XCTAssertNotNil(m.publishedDate)
    }

    /// windows/linux dosyaları GERÇEKTEN `"version": null` ve `minimumOS` YOK.
    /// Bu bir hata değil, "bu kanalda henüz yayın yok" demektir.
    func testUpdateManifest_ToleratesNullVersionAndMissingKeys() throws {
        let json = """
        {"version": null, "channel": "stable", "published": null, "release": null,
         "mandatory": false, "blockedVersions": [], "downloads": {},
         "note": "No windows build has been released yet."}
        """
        let m = try XCTUnwrap(UpdateManifest.parse(Data(json.utf8)))
        XCTAssertNil(m.version)
        XCTAssertNil(m.minimumOS)
        XCTAssertNil(m.download(forArch: "arm64"))
        XCTAssertFalse(m.isBlocked("1.5"))
        // minimumOS yoksa kısıtlama da yok
        XCTAssertTrue(m.meetsMinimumOS(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)))
    }

    func testUpdateManifest_MinimumOSIsComparedNumerically() throws {
        let m = try XCTUnwrap(UpdateManifest.parse(Data(macManifestJSON.utf8)))
        XCTAssertTrue(m.meetsMinimumOS(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)))
        XCTAssertTrue(m.meetsMinimumOS(OperatingSystemVersion(majorVersion: 15, minorVersion: 1, patchVersion: 0)))
        XCTAssertFalse(m.meetsMinimumOS(OperatingSystemVersion(majorVersion: 13, minorVersion: 6, patchVersion: 0)))
    }

    func testUpdateManifest_URLIsBuiltOnlyFromTheDocumentedPattern() {
        XCTAssertEqual(UpdateManifest.url(channel: .stable)?.absoluteString,
                       "https://macitkaraca.github.io/brampp/updates/macos/stable.json")
        XCTAssertEqual(UpdateManifest.url(channel: .nightly)?.absoluteString,
                       "https://macitkaraca.github.io/brampp/updates/macos/nightly.json")
        // Bilinmeyen kanal adı kararlıya düşer — olmayan bir dosya sonsuza dek sorulmaz
        XCTAssertEqual(UpdateChannel.from("kanalyok"), .stable)
        XCTAssertEqual(UpdateChannel.from("beta"), .beta)
        // Bugün GERÇEKTEN yayınlanan tek kanal
        XCTAssertTrue(UpdateChannel.stable.isPublished)
        XCTAssertFalse(UpdateChannel.beta.isPublished)
    }

    func testUpdateManifest_GarbageJSONIsNotAnError() {
        XCTAssertNil(UpdateManifest.parse(Data("bu json değil".utf8)))
        XCTAssertNil(UpdateManifest.parse(Data()))
    }

    // MARK: - Manifest ↔ API sürüm önceliği (UpdateChecker.resolve)

    /// Verilen alanlarla bir manifest kurar. JSON üzerinden gider ki testler
    /// çözümleyicinin kendisini de kullansın — üretimde okunan yol budur.
    private func manifest(version: String?,
                          minimumOS: String? = "14.0",
                          mandatory: Bool = false,
                          blocked: [String] = []) -> UpdateManifest {
        let v = version.map { "\"\($0)\"" } ?? "null"
        let os = minimumOS.map { "\"\($0)\"" } ?? "null"
        let blockedList = blocked.map { "\"\($0)\"" }.joined(separator: ", ")
        let json = """
        {
          "version": \(v),
          "channel": "stable",
          "published": "2026-08-10",
          "release": "https://github.com/macitkaraca/brampp/releases/tag/v\(version ?? "0")",
          "minimumOS": \(os),
          "mandatory": \(mandatory),
          "blockedVersions": [\(blockedList)],
          "downloads": {
            "arm64": {
              "url": "https://github.com/macitkaraca/brampp/releases/download/v\(version ?? "0")/BRAMPP-\(version ?? "0").dmg",
              "sha256": "\(String(repeating: "a", count: 64))"
            }
          }
        }
        """
        // swiftlint:disable:next force_unwrapping — sabit, testin kendi ürettiği JSON
        return UpdateManifest.parse(Data(json.utf8))!
    }

    private func apiRelease(_ version: String) -> UpdateChecker.APIRelease {
        UpdateChecker.APIRelease(
            version: version,
            tag: "v\(version)",
            pageURL: URL(string: "https://github.com/macitkaraca/brampp/releases/tag/v\(version)")!,
            notes: "notlar \(version)",
            publishedAt: nil)
    }

    private let sonoma = OperatingSystemVersion(majorVersion: 14, minorVersion: 4, patchVersion: 1)
    private let sequoia = OperatingSystemVersion(majorVersion: 15, minorVersion: 1, patchVersion: 0)

    /// **YAŞANMIŞ HATA.** 1.5 yayınlanmıştı, `docs/updates/macos/stable.json` hâlâ
    /// "1.4" diyordu ve hiçbir betik o dosyayı yazmıyordu. Manifesti TEK kaynak sayan
    /// denetim HERKESE sonsuza dek "güncelsiniz" derdi — üstelik eski API tabanlı
    /// denetleyiciye göre bir GERİLEME. Bayat manifest SESSİZLİK ANLAMINA GELEMEZ.
    func testUpdateResolve_LaggingManifestStillYieldsTheAPIVersion() {
        let r = UpdateChecker.resolve(current: "1.5",
                                      manifest: manifest(version: "1.4"),
                                      api: apiRelease("1.6"),
                                      channel: "stable",
                                      os: sonoma)
        guard case .updateAvailable(let current, let release) = r else {
            return XCTFail("bayat manifest güncellemeyi yutmamalı, gelen: \(r)")
        }
        XCTAssertEqual(current, "1.5")
        XCTAssertEqual(release.version, "1.6")
        // Manifest 1.6'yı ANLATMIYOR: oradaki sha256 başka bir dosyanın özeti.
        // Doğrulanamayacak bir indirme sunulmaz — kullanıcı sürüm sayfasına gider.
        XCTAssertNil(release.sha256, "bayat manifestin sağlaması BAŞKA sürüme ait")
        XCTAssertNil(release.assetURL)
        XCTAssertFalse(release.manifestBacked)
        // Notlar API'den gelir ve o sürüme aittir
        XCTAssertEqual(release.notes, "notlar 1.6")
    }

    /// Manifest ÖNDEYSE ayrıntıların kaynağı odur: sha256 olmadan uygulama içi
    /// indirme hiç açılmaz, dolayısıyla bu yol özelliğin çalıştığı tek yoldur.
    func testUpdateResolve_ManifestWinsWhenItIsTheNewerSource() {
        let r = UpdateChecker.resolve(current: "1.5",
                                      manifest: manifest(version: "1.6", mandatory: true),
                                      api: apiRelease("1.5"),
                                      channel: "stable",
                                      os: sonoma)
        guard case .updateAvailable(_, let release) = r else { return XCTFail("gelen: \(r)") }
        XCTAssertEqual(release.version, "1.6")
        XCTAssertEqual(release.sha256?.count, 64)
        XCTAssertNotNil(release.assetURL)
        XCTAssertTrue(release.manifestBacked)
        XCTAssertTrue(release.mandatory)
        // API 1.5'i gösteriyor — 1.5'in notlarını 1.6 başlığının altına koymak yalan olurdu
        XCTAssertEqual(release.notes, "")
    }

    /// İki kaynak da AYNI sürümü söylüyorsa ayrıntılar manifestten gelir ve
    /// notlar da kullanılır — özelliğin normal günü budur.
    func testUpdateResolve_AgreementUsesManifestDetailsAndAPINotes() {
        let r = UpdateChecker.resolve(current: "1.5",
                                      manifest: manifest(version: "1.6"),
                                      api: apiRelease("1.6"),
                                      channel: "stable",
                                      os: sonoma)
        guard case .updateAvailable(_, let release) = r else { return XCTFail("gelen: \(r)") }
        XCTAssertEqual(release.sha256?.count, 64)
        XCTAssertEqual(release.notes, "notlar 1.6")
    }

    /// Manifest okunamadıysa (ağ yok, 404, bozuk JSON) API'ye düşülür — eski
    /// davranış korunur, ama sağlama yoktur.
    func testUpdateResolve_FallsBackToTheAPIWhenTheManifestIsUnreadable() {
        let r = UpdateChecker.resolve(current: "1.5", manifest: nil, api: apiRelease("1.6"),
                                      channel: "stable", os: sonoma)
        guard case .updateAvailable(_, let release) = r else { return XCTFail("gelen: \(r)") }
        XCTAssertEqual(release.version, "1.6")
        XCTAssertNil(release.sha256)
        XCTAssertFalse(release.manifestBacked)
    }

    /// Hiçbir kaynağa ULAŞILAMADIYSA başarısızlık; manifest okunup "bu kanalda
    /// yayın yok" dediyse HATA DEĞİL (spec: "A missing manifest is not an error").
    func testUpdateResolve_NoSourceIsFailure_NullVersionIsNot() {
        XCTAssertEqual(UpdateChecker.resolve(current: "1.5", manifest: nil, api: nil,
                                             channel: "stable", os: sonoma), .failed)
        XCTAssertEqual(UpdateChecker.resolve(current: "1.5",
                                             manifest: manifest(version: nil),
                                             api: nil, channel: "stable", os: sonoma),
                       .upToDate(current: "1.5"))
    }

    // MARK: - Sorunlu KURULU sürüm (blockedVersions)

    /// **ASIL SENARYO** (spec/update-manifest.md): 1.6 yayınlandı, zararlı çıktı,
    /// listeye eklendi. Manifestin `version`'ı HÂLÂ 1.6 — yani "daha yeni sürüm"
    /// yok. Yalnızca `isNewer`e bakan bir denetim tam da uyarılması gereken
    /// kullanıcıya "güncelsiniz" der ve `blockedVersions` hiç ateşlenemez.
    func testUpdateResolve_BlockedCurrentWarnsEvenWithNoNewerVersion() {
        let r = UpdateChecker.resolve(current: "1.6",
                                      manifest: manifest(version: "1.6", blocked: ["1.6"]),
                                      api: apiRelease("1.6"),
                                      channel: "stable",
                                      os: sonoma)
        guard case .currentBlocked(let current, let release) = r else {
            return XCTFail("sorunlu kurulu sürüm susturulamaz, gelen: \(r)")
        }
        XCTAssertEqual(current, "1.6")
        XCTAssertTrue(release.blockedCurrent)
        // Kurulacak bir şey YOK — kullanıcının zaten çalıştırdığı sürümü yeniden
        // indirtmek anlamsız olurdu; arayüz yalnızca sürüm sayfasını önerir.
        XCTAssertNil(release.assetURL)
        XCTAssertNil(release.sha256)
    }

    /// `blockedVersions` manifestin KENDİ sürümünü değil, KURULU sürümü anlatır —
    /// bu yüzden manifest bayatken de okunur ve API yolundaki sonuca taşınır.
    func testUpdateResolve_BlockedCurrentSurvivesALaggingManifest() {
        let r = UpdateChecker.resolve(current: "1.5",
                                      manifest: manifest(version: "1.4", blocked: ["v1.5"]),
                                      api: apiRelease("1.6"),
                                      channel: "stable",
                                      os: sonoma)
        guard case .updateAvailable(_, let release) = r else { return XCTFail("gelen: \(r)") }
        XCTAssertEqual(release.version, "1.6")
        XCTAssertTrue(release.blockedCurrent, "sorunlu işaret bayat manifestte de geçerlidir")
    }

    /// Kurulu sürüm sorunlu DEĞİLSE ve yenisi de yoksa sonuç sade "güncel"dir.
    func testUpdateResolve_UpToDateWhenNothingIsWrong() {
        XCTAssertEqual(UpdateChecker.resolve(current: "1.6",
                                             manifest: manifest(version: "1.6"),
                                             api: apiRelease("1.6"),
                                             channel: "stable", os: sonoma),
                       .upToDate(current: "1.6"))
    }

    /// `decide()` 0. kuralı `latest == current` iken de çalışmalı: sorunlu sürüm
    /// uyarısını taşıyan tek yol o. Kural 1'in `guard`ı önce dönseydi uyarı ölürdü.
    func testUpdatePrompt_BlockedCurrentShowsWithNoNewerVersion() {
        XCTAssertEqual(decide(current: "1.6", latest: "1.6", blocked: true), .show)
    }

    // MARK: - minimumOS kapısı

    /// Manifest macOS 15 istiyorsa macOS 14'teki kullanıcıya İNDİRME SUNULMAZ.
    /// Aksi halde ~60 MB iner, dört kapıdan da geçer, kurulur ve AÇILMAZ.
    func testUpdateResolve_MinimumOSClosesTheDownloadButDoesNotSilence() {
        let m = manifest(version: "1.6", minimumOS: "15.0")
        let blocked = UpdateChecker.resolve(current: "1.5", manifest: m, api: apiRelease("1.6"),
                                            channel: "stable", os: sonoma)
        guard case .updateAvailable(_, let release) = blocked else {
            return XCTFail("sürüm GERÇEKTEN var — susmak yalan olurdu, gelen: \(blocked)")
        }
        XCTAssertNil(release.assetURL, "macOS yetmiyorken indirme adresi verilmemeli")
        XCTAssertNil(release.sha256)
        XCTAssertEqual(release.requiredOS, "15.0", "arayüz nedeni söyleyebilmeli")

        // Aynı manifest, yeterli macOS → indirme açık
        let ok = UpdateChecker.resolve(current: "1.5", manifest: m, api: apiRelease("1.6"),
                                       channel: "stable", os: sequoia)
        guard case .updateAvailable(_, let okRelease) = ok else { return XCTFail("gelen: \(ok)") }
        XCTAssertNotNil(okRelease.assetURL)
        XCTAssertNil(okRelease.requiredOS)
    }

    /// `minimumOS` manifestin KENDİ sürümünü anlatır. Manifest bayatken API'nin
    /// gösterdiği sürüme uygulanması, ilgisiz bir kısıtı dayatmak olurdu.
    func testUpdateResolve_MinimumOSDoesNotLeakOntoTheAPIVersion() {
        let r = UpdateChecker.resolve(current: "1.5",
                                      manifest: manifest(version: "1.4", minimumOS: "15.0"),
                                      api: apiRelease("1.6"),
                                      channel: "stable",
                                      os: sonoma)
        guard case .updateAvailable(_, let release) = r else { return XCTFail("gelen: \(r)") }
        XCTAssertEqual(release.version, "1.6")
        XCTAssertNil(release.requiredOS, "bayat manifestin minimumOS'u 1.6'yı bağlamaz")
    }

    // MARK: - Sürüm notu çözümleme (UpdateNotes)

    func testUpdateNotes_SplitsHeadingsBulletsAndRules() {
        let raw = """
        ## Yenilikler\r
        - İlk madde
        * İkinci madde
        3. Üçüncü madde

        ---

        Düz bir paragraf.
        """
        let (blocks, truncated) = UpdateNotes.render(raw)
        XCTAssertFalse(truncated)
        guard blocks.count == 6 else {
            return XCTFail("6 blok bekleniyordu, \(blocks.count) geldi")
        }
        XCTAssertEqual(blocks[0], .heading("Yenilikler"))   // \r\n normalize edilmeli
        if case .bullet(let a) = blocks[1] { XCTAssertEqual(String(a.characters), "İlk madde") }
        else { XCTFail("madde bekleniyordu") }
        if case .bullet = blocks[2] {} else { XCTFail("* maddesi bekleniyordu") }
        if case .bullet = blocks[3] {} else { XCTFail("numaralı madde bekleniyordu") }
        XCTAssertEqual(blocks[4], .rule)
        if case .paragraph = blocks[5] {} else { XCTFail("paragraf bekleniyordu") }
    }

    /// Boş satırlar blok ÜRETMEZ — aksi halde notların yarısı boş paragraf olurdu.
    func testUpdateNotes_BlankLinesCollapseAndEmptyInputYieldsNothing() {
        let (blocks, _) = UpdateNotes.render("\n\n\n   \n\n")
        XCTAssertTrue(blocks.isEmpty)
        XCTAssertTrue(UpdateNotes.render("").blocks.isEmpty)
        // Tek satır, boş satırlarla çevrili → tek blok
        XCTAssertEqual(UpdateNotes.render("\n\nmerhaba\n\n\n").blocks.count, 1)
    }

    func testUpdateNotes_TruncatesAtALineBoundary() {
        let raw = (1...200).map { "satır \($0) ------------------------------" }.joined(separator: "\n")
        let (blocks, truncated) = UpdateNotes.render(raw, limit: 300)
        XCTAssertTrue(truncated)
        XCTAssertFalse(blocks.isEmpty)
        // Kesme satır sınırında: son blok yarım bir satır olmamalı
        let text = UpdateNotes.plainText(blocks)
        XCTAssertTrue(text.hasSuffix("------"), "satır ortasından kesilmiş: \(text.suffix(40))")
        XCTAssertLessThanOrEqual(text.count, 300)
        // Sınırın altındaki metin hiç kısaltılmaz
        XCTAssertFalse(UpdateNotes.render("kısa", limit: 300).truncated)
    }

    /// Sürüm notu UYGULAMANIN DIŞINDA yazılmış, ağdan gelen metindir. `file://`
    /// ya da özel şemalı bir bağlantı tıklanabilir kalmamalı.
    func testUpdateNotes_StripsNonHTTPLinks() {
        // Markdown çözümleyicisi file:// ve javascript: bağlantılarını GERÇEKTEN üretir —
        // süzgeç olmasa üçü de tıklanabilir kalırdı.
        let (blocks, _) = UpdateNotes.render(
            "[zararsız](https://example.com) [dosya](file:///etc/passwd) [betik](javascript:x)")
        guard case .paragraph(let attributed) = blocks.first else {
            return XCTFail("paragraf bekleniyordu")
        }
        let links = attributed.runs.compactMap { $0.link?.scheme }
        XCTAssertEqual(links, ["https"], "http(s) dışı şema tıklanabilir kaldı: \(links)")
        // Metin KAYBOLMAZ, yalnızca bağlantılığı gider
        XCTAssertTrue(String(attributed.characters).contains("dosya"))
        XCTAssertTrue(String(attributed.characters).contains("betik"))
    }

    /// Süzgeç doğrudan: elle kurulmuş bir `file://` bağlantısı da düşürülmeli.
    func testUpdateNotes_StripUnsafeLinksKeepsTextDropsScheme() {
        var safe = AttributedString("güvenli ")
        safe.link = URL(string: "https://x.example")
        var unsafe = AttributedString("tehlikeli")
        unsafe.link = URL(string: "file:///etc/passwd")
        var combined = safe + unsafe
        XCTAssertEqual(combined.runs.compactMap { $0.link }.count, 2)

        UpdateNotes.stripUnsafeLinks(&combined)
        XCTAssertEqual(combined.runs.compactMap { $0.link?.scheme }, ["https"])
        XCTAssertEqual(String(combined.characters), "güvenli tehlikeli")
    }

    func testUpdateNotes_LineClassifiersAreStrict() {
        XCTAssertTrue(UpdateNotes.isRule("---"))
        XCTAssertTrue(UpdateNotes.isRule("***"))
        XCTAssertFalse(UpdateNotes.isRule("--"))
        XCTAssertFalse(UpdateNotes.isRule("-*-"))
        XCTAssertEqual(UpdateNotes.headingText("### Başlık"), "Başlık")
        XCTAssertNil(UpdateNotes.headingText("#Boşluksuz"))         // Markdown değil
        XCTAssertNil(UpdateNotes.headingText("####### Yedi diyez"))  // en fazla 6
        XCTAssertEqual(UpdateNotes.bulletText("- madde"), "madde")
        XCTAssertEqual(UpdateNotes.bulletText("12. madde"), "madde")
        XCTAssertNil(UpdateNotes.bulletText("-tire, madde değil"))
        XCTAssertNil(UpdateNotes.bulletText("2026. yılında"))        // 4 hane → numaralı madde değil
    }

    // MARK: - AppSettings: güncelleme alanları

    /// **VARSAYILANLAR BORU HATTINI ULAŞILABİLİR BIRAKMALI.** `updateMode` `notify`
    /// iken bildirim penceresinin ana düğmesi yalnızca sürüm sayfasını açar
    /// (`UpdatePromptView.primaryAction`), yani kutudan çıktığı hâliyle indirme +
    /// sha256 + codesign + Team ID + noter onayı zincirini HİÇBİR kullanıcı görmezdi.
    /// İki alan iki ayrı soruyu yanıtlar ve varsayılanları bilerek farklı yönde:
    /// düğme indirmeyi SUNAR, ama tıklanmadan hiçbir şey İNMEZ.
    func testAppSettings_UpdateFieldDefaults() {
        let s = AppSettings()
        XCTAssertEqual(s.updateChannel, "stable")
        XCTAssertTrue(s.updateAutoCheck)
        XCTAssertFalse(s.updateAutoDownload)          // indirme kullanıcının bilinçli tercihi
        XCTAssertEqual(s.updateMode, "download")
        XCTAssertNotEqual(s.updateMode, UpdateMode.notify.rawValue,
                          "varsayılan `notify` olursa indirme/doğrulama boru hattı ULAŞILAMAZ")
        // Pencerenin ana düğmesinin indirmeyi sunması için gereken tam koşul
        XCTAssertNotEqual(UpdateMode.from(s.updateMode), .notify)
        XCTAssertEqual(s.updateSkippedVersion, "")
        XCTAssertEqual(s.updateSnoozeUntil, 0)
        XCTAssertEqual(s.updateLastCheck, 0)
    }

    /// GÜNCELLEME ALANLARINDAN ÖNCEKİ bir settings.json hâlâ çözülmeli.
    func testAppSettings_PreUpdateJSONStillDecodes() throws {
        let legacy = """
        {"defaultPHPVersion":"8.4","autoStartServices":true,"mcpServerPort":9000}
        """
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(legacy.utf8))
        XCTAssertTrue(s.autoStartServices)
        XCTAssertEqual(s.mcpServerPort, 9000)
        // Yeni alanlar varsayılana düşer, throw YOK
        XCTAssertEqual(s.updateChannel, "stable")
        XCTAssertTrue(s.updateAutoCheck)
        XCTAssertEqual(s.updateSnoozeUntil, 0)
        // Eski dosyadan gelen kullanıcı da boru hattını görebilmeli — çözme yolundaki
        // varsayılan `init()` ile AYNI olmalı, yoksa aynı ürünün iki farklı davranışı olur.
        XCTAssertEqual(s.updateMode, AppSettings().updateMode)
        XCTAssertNotEqual(UpdateMode.from(s.updateMode), .notify)
    }

    func testAppSettings_UpdateFieldsSurviveARoundTrip() throws {
        var s = AppSettings()
        s.updateChannel        = "beta"
        s.updateAutoCheck      = false
        s.updateAutoDownload   = true
        s.updateMode           = "downloadAndOpen"
        s.updateSkippedVersion = "1.6"
        s.updateSnoozeUntil    = 1_800_000_000
        s.updateLastCheck      = 1_700_000_000
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.updateChannel, "beta")
        XCTAssertFalse(back.updateAutoCheck)
        XCTAssertTrue(back.updateAutoDownload)
        XCTAssertEqual(back.updateMode, "downloadAndOpen")
        XCTAssertEqual(back.updateSkippedVersion, "1.6")
        XCTAssertEqual(back.updateSnoozeUntil, 1_800_000_000)
        XCTAssertEqual(back.updateLastCheck, 1_700_000_000)
        XCTAssertEqual(UpdateMode.from(back.updateMode), .downloadAndOpen)
        XCTAssertEqual(UpdateMode.from("uydurma"), .notify)
    }

    /// Açılışta kendiliğinden pencere açma kapısı — test ana uygulamasında KAPALI.
    func testProcessRole_TestHostMayNotPresentLaunchUI() {
        XCTAssertFalse(ProcessRole.mayPresentLaunchUI,
                       "test ana uygulaması açılışta pencere göstermemeli")
    }

    // MARK: - Süreç canlılık denetimi

    /// PID dosyası süreç öldükten sonra da diskte kalır. `app_status` bunu doğrulamadan
    /// raporlayınca ölü bir wrapper PID'i "ayakta" gibi görünüyordu.
    func testProcessIsAlive_DistinguishesLiveAndDeadPIDs() {
        // Kendi sürecimiz kesinlikle yaşıyor
        XCTAssertTrue(NativeProcessManager.isAlive(Int(ProcessInfo.processInfo.processIdentifier)))
        // launchd (1) her zaman var — bize ait değil, EPERM yolunu da sınar
        XCTAssertTrue(NativeProcessManager.isAlive(1))
        // Geçersiz değerler
        XCTAssertFalse(NativeProcessManager.isAlive(0))
        XCTAssertFalse(NativeProcessManager.isAlive(-5))
        // Sistemdeki en büyük PID'in çok üstü — böyle bir süreç olamaz
        XCTAssertFalse(NativeProcessManager.isAlive(99_999_999))
    }

    // MARK: - db_export / db_import yol doğrulaması

    /// Yol kabuk komutuna gömüldüğünden sınırda REDDEDİLİR (kaçış değil).
    func testSQLPath_RejectsShellInjectionAndBadPaths() {
        let bad = [
            "yedek.sql",                              // göreli
            "/tmp/yedek.txt",                         // .sql değil
            "/tmp/`whoami`.sql",                      // komut ikamesi
            "/tmp/$(id).sql",                         // komut ikamesi
            "/tmp/a;rm -rf ~.sql",                    // komut ayracı
            "/tmp/a|tee /etc/passwd.sql",             // boru
            "/tmp/a&b.sql",                           // arka plan
            "/tmp/a>b.sql",                           // yönlendirme
            "/tmp/a\nb.sql",                          // satır sonu
            "/tmp/a\\b.sql",                          // ters bölü
        ]
        for p in bad {
            XCTAssertNotNil(MCPServer.sqlPathRejection(p), "reddedilmeliydi: \(p)")
        }
    }

    /// Meşru yollar geçmeli — tek tırnak DAHİL (Shell.quote onu doğru kaçırır).
    func testSQLPath_AcceptsLegitimatePaths() {
        let good = [
            "/Users/ad/yedekler/blog.sql",
            "/Users/ad/O'Brien/blog-20260729-0130.sql",   // apostrof meşru
            "/Users/ad/Library/Application Support/BRAMPP/backups/db.SQL",  // boşluk + büyük harf uzantı
            "~/yedek.sql",                                // tilde genişletilir
        ]
        for p in good {
            XCTAssertNil(MCPServer.sqlPathRejection(p),
                         "geçmeliydi ama '\(MCPServer.sqlPathRejection(p) ?? "")' reddetti: \(p)")
        }
    }

    // MARK: - Kurulum istemi tespiti

    /// brew'in onay istemi `\n` ile DEĞİL `\r` ile biter ve ANSI renk kodları taşır.
    /// Ölçülen ham çıktı:
    ///   `\e[34m==>\e[0m \e[1mDo you want to proceed with the installation? [y/n]\e[0m\r`
    /// flush() içindeki `\r` kırpması (progress barlar için doğru) accumBuf'ı boşaltıp
    /// istemi yok ediyordu → onPrompt tetiklenmiyor, 10 sn'lik otomatik 'y' hiç
    /// gönderilmiyor, kurulum penceresi sonsuza kadar asılı kalıyordu.
    func testPTYPrompt_DetectedWhenLineEndsWithCarriageReturn() async {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var v: String?
            func set(_ s: String) { lock.lock(); if v == nil { v = s }; lock.unlock() }
            var value: String? { lock.lock(); defer { lock.unlock() }; return v }
        }
        let box = Box()
        // Gerçek brew çıktısının birebir kopyası: önce normal satır, sonra \r ile biten istem
        let script = #"printf '\033[34m==>\033[0m \033[1mFetching dotnet@9\033[0m\n'; "#
                   + #"printf '\033[34m==>\033[0m \033[1mDo you want to proceed with the installation? [y/n]\033[0m\r'; sleep 1"#

        _ = await Shell.streamBashPTY(script, onOutput: { _ in }, onPrompt: { box.set($0) })

        XCTAssertNotNil(box.value, "brew istemi tespit edilmedi — otomatik onay hiç çalışmaz")
        XCTAssertTrue(Shell.containsConfirmationPrompt(box.value ?? ""),
                      "tespit edilen metin istem değil: \(box.value ?? "-")")
    }

    /// Saf desen eşleştirici — ANSI kodlu ve `\r` ile biten gerçek metni tanımalı.
    func testConfirmationPromptPattern_RealBrewOutput() {
        let raw = "\u{1B}[34m==>\u{1B}[0m \u{1B}[1mDo you want to proceed with the installation? [y/n]\u{1B}[0m\r"
        XCTAssertTrue(Shell.containsConfirmationPrompt(raw))
        // Yanlış pozitif olmamalı
        XCTAssertFalse(Shell.containsConfirmationPrompt("==> Downloading https://ghcr.io/v2/homebrew/core"))
        XCTAssertFalse(Shell.containsConfirmationPrompt("Already downloaded: /Users/x/Library/Caches"))
    }

    /// Kaldırılan hizmetin dışındaki paketlere dokunulmaz; Homebrew bunu `uninstall` ve `cleanup`ta kendiliğinden de yapar.
    func testUninstall_LeavesUnrelatedPackages() async {
        for service in Service.defaultServices {
            let script = ServiceManager.uninstallScript(serviceID: service.id, serviceName: service.name, brewName: service.id, brewPrefix: "/brewtest", port: service.port)
            XCTAssertFalse(script.contains("autoremove"), service.id)
        }
        let window = await Shell.streamBashPTY("echo $HOMEBREW_NO_AUTOREMOVE", onOutput: { _ in }), plain = await Shell.bashAsync("echo $HOMEBREW_NO_AUTOREMOVE")
        XCTAssertEqual([window.output, plain.output], ["1", "1"])
    }

    // MARK: - Kurulum penceresinin terminali

    private func screen(_ parts: String...) -> String {
        var s = TerminalScreen()
        parts.forEach { s.write($0) }
        return s.text
    }

    /// Homebrew iki paketi aynı anda böyle çizer (ölçülen çıktı): satırlar yerinde yenilenmeli, çoğalmamalı.
    func testTerminalScreen_RedrawsParallelDownloadsInPlace() {
        func frame(_ a: String, _ b: String) -> String {
            "\u{1B}[?2026h\r\u{1B}[34m⠋\u{1B}[0m \(a)\u{1B}[K\r\n\r\u{1B}[34m⠋\u{1B}[0m \(b)\u{1B}[K\u{1B}[1F\u{1B}[?2026l"
        }
        let done = "\u{1B}[?2026h\r\u{1B}[32m✔︎\u{1B}[0m icu4c\u{1B}[K\r\n\u{1B}[K\r\u{1B}[34m⠙\u{1B}[0m postgresql\u{1B}[K\u{1B}[0G\u{1B}[?2026l"
        XCTAssertEqual(screen("==> Fetching\r\n", frame("icu4c ##", "postgresql #"), frame("icu4c ####", "postgresql ##"), done),
                       "==> Fetching\n✔︎ icu4c\n⠙ postgresql")
    }

    func testTerminalScreen_Basics() {
        XCTAssertEqual(screen("uzun satır\rkısa"), "kısa satır", "satır başına dönmek silmez, üstüne yazar")
        XCTAssertEqual(screen("uzun satır\rkısa\u{1B}[K"), "kısa")
        XCTAssertEqual(screen("a\n  girinti\n\nb\n"), "a\n  girinti\n\nb\n", "girinti ve boş satır korunur")
        XCTAssertEqual(screen("x\u{1B}[3", "2mye", "şil\u{1B}[0", "m"), "xyeşil", "iki okumaya bölünen renk kodu görünmez")
        XCTAssertEqual(screen("\u{1B}]0;başlık\u{07}a\u{1B}]8;;http://x\u{1B}\\b"), "ab")
        XCTAssertEqual(screen("\u{2714}", "\u{FE0E} tamam\r✘"), "✘ tamam", "iki parçalı işaret tek hücredir")
        XCTAssertEqual(screen("a\nb\nc\u{1B}[2A\r\u{1B}[J"), "")
        // Bozuk ve aşırı değerler çökertmemeli
        XCTAssertEqual(screen("a\u{1B}[99999A\u{1B}[99999B\u{1B}[99999D\u{1B}[;H\u{1B}[0;0Hb"), "b")
    }

    /// Ekranın üstünden çıkan satır değişmez; metin iki parçada da eksiksizdir.
    func testTerminalScreen_SettledLinesKeepEveryLine() {
        var s = TerminalScreen(), settled = ""
        for i in 1...200 { s.write("satır \(i)\r\n"); settled += s.takeSettled() }
        XCTAssertEqual(settled + s.text, (1...200).map { "satır \($0)\n" }.joined())
        s.write("\u{1B}[500F\u{1B}[Küst")
        XCTAssertFalse(settled.isEmpty)
        XCTAssertTrue(s.text.hasPrefix("üst\n"), "imleç ekranın üstüne çıkamaz")
    }

    func testDownloadProgress_AddsPercent() {
        func percent(_ line: String) -> String { String(DownloadProgress.withPercent(line).dropFirst(line.count)).filter { !" %".contains($0) } }
        XCTAssertEqual(percent("⠙ Bottle postgresql@18 (18.7)   ####   Downloading  12.3MB/ 21.3MB"), "58")
        XCTAssertEqual(percent("⠙ Bottle x   Downloading 107.0KB/  1.0MB"), "11", "farklı birimler")
        XCTAssertEqual(percent("⠙ Bottle x   Downloading  21.3MB/ 21.3MB"), "100")
        for line in ["⠙ Bottle x   Downloading  16.4KB/-------", "✔︎ Bottle x   Downloaded   21.3MB/ 21.3MB", "==> Downloading https://ghcr.io/v2/a", ""] {
            XCTAssertEqual(DownloadProgress.withPercent(line), line)
        }
    }

    /// 0×0 terminale Homebrew ilerleme çubuğu çizmiyordu.
    func testPTY_HasASize() async {
        let r = await Shell.streamBashPTY("stty size", onOutput: { _ in })
        XCTAssertEqual(r.output, "\(TerminalScreen.rows) \(TerminalScreen.columns)")
    }

    func testTerminalLog_AppendsAndShowsAnswer() async {
        var text = ""
        let log = TerminalLog(after: "başlık\n") { text = $0 }
        let r = await log.run(#"stty -echo; printf 'Proceed? [y/n] '; read a; echo "cevap=$a"; printf 'son'"#) { _ in log.answer("y") }
        XCTAssertTrue(r.isSuccess)
        XCTAssertEqual(text, "başlık\nProceed? [y/n]\n> y\ncevap=y\nson\n")
    }

    /// Betik gerçek kabukta koşar; sahte pecl kendisine verilenleri yazar.
    func testExtensionInstallScript_PassesOptions() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("brampp test \(UUID().uuidString.prefix(6))").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        let fm = FileManager.default
        for folder in ["bin", "opt/autoconf", "opt/pkgconf", "opt/php@8.5/bin"] { try fm.createDirectory(atPath: "\(base)/\(folder)", withIntermediateDirectories: true) }
        for (file, text) in [("bin/brew", "#!/bin/bash\necho \"brew $*\"\n"), ("opt/php@8.5/bin/pecl", "#!/bin/bash\nfor a in \"$@\"; do echo \"[$a]\"; done\n")] {
            try text.write(toFile: "\(base)/\(file)", atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(base)/\(file)")
        }
        func run(_ name: String) async throws -> String {
            let ext = try XCTUnwrap(PHPExtension.popularExtensions.first { $0.name == name })
            return await Shell.bashAsync(ext.installScript(php: "8.5", brewPrefix: base)).output
        }
        let redis = try await run("redis"), memcached = try await run("memcached"), yaml = try await run("yaml")
        XCTAssertEqual(redis, "[install]\n[redis]")
        XCTAssertTrue(memcached.hasPrefix("brew install libmemcached\n[install]\n[-D]\n[with-libmemcached-dir=\"\(base)/opt/libmemcached\" with-zlib-dir=\"/"), memcached)
        XCTAssertTrue(memcached.hasSuffix("/usr\" enable-memcached-sasl=\"no\"]\n[memcached]"), memcached)
        XCTAssertEqual(yaml, "brew install libyaml\n[install]\n[-D]\n[with-yaml=\"\(base)/opt/libyaml\"]\n[yaml]")
    }

    /// composer PHP 8.6'ya bağlı olduğu için kaldırma reddediliyordu. Betik sahte brew ile gerçekten koşar.
    func testUninstallPHP_WorksWithDependentsAndRemovesItsExtensions() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("brampp php \(UUID().uuidString.prefix(6))").path, fm = FileManager.default
        defer { try? fm.removeItem(atPath: base) }
        for folder in ["bin", "etc/php/8.6", "etc/php/8.5", "lib/php/pecl/20261112", "lib/php/pecl/20250925", "share/pear", "share/pear@8.5", "opt/php@8.5/bin", "opt/php@8.4/bin"] {
            try fm.createDirectory(atPath: "\(base)/\(folder)", withIntermediateDirectories: true)
        }
        func program(_ path: String, _ text: String) throws {
            try text.write(toFile: "\(base)/\(path)", atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(base)/\(path)")
        }
        try program("bin/php", "86"); try program("opt/php@8.5/bin/php", "85"); try program("opt/php@8.4/bin/php", "84")
        try program("bin/brew", """
            #!/bin/bash
            b="$(dirname "$0")"
            case "$1" in
              uninstall) [[ "$*" == *--ignore-dependencies* ]] || { echo "Refusing: required by composer"; exit 1; }; rm "$b/php" ;;
              list) exit 1 ;;
              link) cp "$b/../opt/$3/bin/php" "$b/php" ;;
            esac
            """)
        let script = ServiceManager.uninstallScript(serviceID: "php@8.6", serviceName: "PHP 8.6", brewName: "php", brewPrefix: base)
        let r = await Shell.bashAsync(script)
        XCTAssertTrue(r.isSuccess, r.output + r.error)
        XCTAssertEqual(FileHelper.readString("\(base)/bin/php"), "85", "composer çalışsın diye php komutu 8.5'e bağlanır")
        for gone in ["etc/php/8.6", "lib/php/pecl/20261112", "share/pear"] { XCTAssertFalse(fm.fileExists(atPath: "\(base)/\(gone)"), gone) }
        for kept in ["etc/php/8.5", "lib/php/pecl/20250925", "share/pear@8.5"] { XCTAssertTrue(fm.fileExists(atPath: "\(base)/\(kept)"), kept) }
    }

    /// Python'un klasöründe başka paketlerin bağlantıları da durur; silinince yeniden bağlanırlar.
    func testUninstallPython_RelinksPackagesThatUseIt() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("brampp py \(UUID().uuidString.prefix(6))").path, fm = FileManager.default
        defer { try? fm.removeItem(atPath: base) }
        for folder in ["bin", "lib/python3.14/site-packages", "Cellar/numpy", "var/homebrew/linked"] { try fm.createDirectory(atPath: "\(base)/\(folder)", withIntermediateDirectories: true) }
        try fm.createSymbolicLink(atPath: "\(base)/var/homebrew/linked/numpy", withDestinationPath: "\(base)/Cellar/numpy")
        XCTAssertTrue(FileHelper.write("x", to: "\(base)/lib/python3.14/site-packages/kendi.py"))
        try """
            #!/bin/bash
            b="$(cd "$(dirname "$0")/.." && pwd)"
            case "$1" in
              uses) echo numpy; echo bagli-olmayan ;;
              list) exit 1 ;;
              link) mkdir -p "$b/lib/python3.14/site-packages"; ln -s "$b/Cellar/$2" "$b/lib/python3.14/site-packages/$2" ;;
            esac
            """.write(toFile: "\(base)/bin/brew", atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(base)/bin/brew")
        let r = await Shell.bashAsync(ServiceManager.uninstallScript(serviceID: "python@3.14", serviceName: "Python 3.14", brewName: "python@3.14", brewPrefix: base))
        XCTAssertTrue(r.isSuccess, r.output + r.error)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: "\(base)/lib/python3.14/site-packages"), ["numpy"])
    }

    func testUninstall_ListsPackagesThatUseTheService() {
        var plan = ServiceManager.uninstallPlan(forServiceID: "php@8.6", brewPrefix: "/brewtest")
        XCTAssertFalse(plan.confirmationMessage { $0 }.contains("svc.uninstall.dependents"))
        plan.dependents = ["composer"]
        XCTAssertTrue(plan.confirmationMessage { $0 }.contains("svc.uninstall.dependents\n• composer"))
        XCTAssertFalse(plan.destroysData)
    }

    /// Kurulu PHP'ler klasör adını doğrular: yanlış ad başka bir sürümün eklentilerini silerdi.
    func testExtensionFolder_MatchesInstalledPHP() {
        XCTAssertEqual(Set(PHPVersion.allCases.map(\.extensionFolder)).count, PHPVersion.allCases.count)
        for version in PHPVersion.allCases where version.isInstalled {
            let folder = Shell.run("\(PathConfig.phpOpt)/php@\(version.rawValue)/bin/php-config", arguments: ["--extension-dir"]).output
            XCTAssertEqual((folder as NSString).lastPathComponent, version.extensionFolder, version.rawValue)
        }
    }

    /// my.cnf her kayıtta baştan yazılıyordu: bir ayarı değiştirmek önceden kaydedilenleri siliyordu.
    func testDatabaseConfig_ChangesOnlyWhatWasEdited() {
        func edit(_ config: DatabaseConfig, _ content: String, _ changes: [String: String]) -> String {
            let shown = config.settings(in: content)
            return config.updated(content, with: shown.map { var s = $0; s.value = changes[s.name] ?? s.value; return s }, shown: shown)
        }
        func value(_ config: DatabaseConfig, _ content: String, _ name: String) -> String? { config.settings(in: content).first { $0.name == name }?.value }

        let first = edit(.mariadb, "", ["max_connections": "300"])
        XCTAssertTrue(first.hasSuffix("[mariadbd]\nmax_connections = 300\n"), first)
        let second = edit(.mariadb, first, ["max_allowed_packet": "256M"])
        XCTAssertEqual(second, first + "max_allowed_packet = 256M\n", "önceki ayar durmalı")
        XCTAssertEqual(edit(.mariadb, second, [:]), second)
        XCTAssertEqual(edit(.mariadb, second, ["max_connections": " "]), second, "boş değer yazılmaz")

        let pg = "#work_mem = 4MB\t\t# min 64kB\nshared_buffers = 128MB\t# açıklama\nshared_buffers = 1GB\n#maintenance_work_mem = 64MB\nlisten_addresses = 'localhost'"
        XCTAssertEqual(value(.postgresql("18"), pg, "shared_buffers"), "1GB", "son tanım geçerlidir")
        XCTAssertEqual(value(.postgresql("18"), pg, "listen_addresses"), "'localhost'")
        XCTAssertEqual(edit(.postgresql("18"), pg, ["work_mem": "16MB", "shared_buffers": "2GB", "max_connections": "50"]),
                       "work_mem = 16MB\nshared_buffers = 128MB\t# açıklama\nshared_buffers = 2GB\n#maintenance_work_mem = 64MB\nlisten_addresses = 'localhost'\nmax_connections = 50\n")

        let redis = "# maxmemory <bytes>\nmaxmemory-policy allkeys-lru\ntimeout 0\n"
        XCTAssertEqual(value(.redis, redis, "maxmemory-policy"), "allkeys-lru")
        XCTAssertEqual(value(.redis, redis, "maxmemory"), "0")
        XCTAssertEqual(edit(.redis, redis, ["maxmemory": "256mb", "timeout": "30"]), "maxmemory 256mb\nmaxmemory-policy allkeys-lru\ntimeout 30\n")
    }

    func testPHPIniSettings_RecommendedValuesAreConsistent() throws {
        let all = PHPIniSetting.commonSettings
        func bytes(_ name: String) throws -> Int { try XCTUnwrap(all.first { $0.name == name }.flatMap { Domain.bytes($0.recommended) }) }
        XCTAssertGreaterThan(try bytes("post_max_size"), try bytes("upload_max_filesize"))
        XCTAssertGreaterThan(try bytes("memory_limit"), try bytes("post_max_size"))
        for setting in all {
            if setting.name != "date.timezone" { XCTAssertTrue(setting.options.contains(setting.recommended) && setting.options.contains(setting.currentValue), setting.name) }
            XCTAssertNotNil(L10n.catalog[setting.description], setting.description)
        }
        // Gerçek PHP kabul ediyor mu? Dosyada yorumda duran satırların yerine girer.
        let text = all.reduce(";opcache.memory_consumption=128\nmemory_limit = 128M\n") { PHPExtensionManager.setting($1.name, to: $1.recommended, in: $0) }
        XCTAssertEqual(text.components(separatedBy: "memory_limit").count, 2)
        guard let php = PHPVersion.allCases.map({ PathConfig.phpBin(version: $0.rawValue) }).last(where: FileHelper.exists) else { throw XCTSkip("PHP kurulu değil") }
        let file = NSTemporaryDirectory() + "brampp-\(UUID().uuidString).ini"; defer { FileHelper.remove(file) }
        XCTAssertTrue(FileHelper.write(text, to: file))
        for setting in all where !setting.name.hasPrefix("opcache") && !["display_errors", "error_reporting", "max_execution_time"].contains(setting.name) {
            XCTAssertEqual(Shell.run(php, arguments: ["-c", file, "-r", "echo ini_get('\(setting.name)');"]).output, setting.recommended, setting.name)
        }
    }

    /// Homebrew'un PHP'sinde gömülü olan eklenti ayrıca yüklenemez: soap öyle işaretli değildi, açınca PHP her açılışta uyarı veriyordu.
    func testExtensions_BuiltInFlagMatchesHomebrewPHP() throws {
        guard PHPVersion.standard.isInstalled else { throw XCTSkip("PHP kurulu değil") }
        let builtIn = Set(Shell.run(PathConfig.phpBin(version: PHPVersion.standard.rawValue), arguments: ["-n", "-m"]).output.lowercased().components(separatedBy: "\n"))
        for ext in PHPExtension.popularExtensions where ext.name != "opcache" { XCTAssertEqual(ext.isBuiltIn, builtIn.contains(ext.name), ext.name) }
    }

    func testPeclReason_HasNoColorCodes() {
        let r = Shell.Result(output: "==> Downloading\r\n\u{1B}[31mError:\u{1B}[0m No such formula\r\n", error: "", exitCode: 1)
        XCTAssertEqual(PHPExtensionManager.peclReason(r), "Error: No such formula")
    }

    /// Bu satır yoksa PostgreSQL'e bağlanan PHP süreci macOS'ta çöküyor. Bir kez yazılır, ikinci havuza taşmaz.
    func testPHPPools_TurnOffKerberosForPostgres() {
        let fix = PHPFPMConfigManager.pgsqlFix, one = PHPFPMConfigManager.normalized("[www]\nlisten = 127.0.0.1:9000\n[site2]\nlisten = 1\n", version: "8.5")
        XCTAssertEqual(one.components(separatedBy: fix).count, 2)
        XCTAssertTrue(one.range(of: fix)!.lowerBound < one.range(of: "[site2]")!.lowerBound)
        XCTAssertEqual(PHPFPMConfigManager.normalized(one, version: "8.5"), one)
        var site = Domain(name: "magaza.test", platform: .php); site.phpMemoryLimit = "256M"
        XCTAssertTrue(PHPSitePools.config(for: site)?.contains(fix) == true)
    }

    /// Mac yalnızca yayında paylaşım varken uyanık tutulur.
    func testTunnel_KeepsMacAwakeOnlyWhileLive() {
        let manager = TunnelManager(consoleStore: ConsoleStore())
        func tunnel(_ state: Tunnel.State) -> [String: Tunnel] {
            ["magaza.test": Tunnel(domainName: "magaza.test", origin: "https://127.0.0.1", publicURL: "https://a.trycloudflare.com", pid: 1, startedAt: Date(), state: state)]
        }
        XCTAssertNil(manager.awake)
        manager.setTunnelsForTesting(tunnel(.starting)); XCTAssertNil(manager.awake)
        manager.setTunnelsForTesting(tunnel(.active)); XCTAssertNotNil(manager.awake)
        let first = manager.awake
        manager.setTunnelsForTesting(tunnel(.active)); XCTAssertTrue(manager.awake === first, "her değişiklikte yenisi alınmaz")
        manager.setTunnelsForTesting(tunnel(.failed("x"))); XCTAssertNil(manager.awake)
        manager.setTunnelsForTesting(tunnel(.active))
        manager.setTunnelsForTesting([:]); XCTAssertNil(manager.awake)
    }

    // MARK: - Servis bağımlılık sırası

    /// ASP.NET Core uygulaması Kestrel portunda dinler ve dışarıya YALNIZCA ters vekil
    /// üzerinden açılır — bağlı web sunucusu bağımlılık listesinin İLK öğesi olmalı.
    func testDependencyOrder_DotnetIncludesBoundWebServer() {
        let apacheApp = Domain(name: "api.example.local", platform: .dotnet, webServer: .apache)
        XCTAssertEqual(DomainManager.dependencyOrder(for: apacheApp, apacheCompanionAvailable: true),
                       ["httpd"])

        let nginxApp = Domain(name: "api2.example.local", platform: .dotnet, webServer: .nginx)
        // Nginx domaini bare URL (80/443) için Apache companion vhost'una da bağlı
        XCTAssertEqual(DomainManager.dependencyOrder(for: nginxApp, apacheCompanionAvailable: true),
                       ["nginx", "httpd"])
        // Apache kurulu değilse companion eklenmemeli
        XCTAssertEqual(DomainManager.dependencyOrder(for: nginxApp, apacheCompanionAvailable: false),
                       ["nginx"])
    }

    /// Web sunucusu önce, kullanıcının seçtiği DB/önbellek servisleri sonra gelmeli.
    func testDependencyOrder_WebServerBeforeUserSelected() {
        var d = Domain(name: "shop.example.local", platform: .dotnet, webServer: .nginx)
        d.serviceDependencies = ["mariadb", "redis"]
        XCTAssertEqual(DomainManager.dependencyOrder(for: d, apacheCompanionAvailable: false),
                       ["nginx", "mariadb", "redis"])
    }

    /// Kullanıcı web sunucusunu bağımlılık olarak DA seçmişse iki kez başlatılmamalı.
    func testDependencyOrder_DeduplicatesWebServer() {
        var d = Domain(name: "dup.example.local", platform: .dotnet, webServer: .apache)
        d.serviceDependencies = ["httpd", "mariadb", "httpd"]
        XCTAssertEqual(DomainManager.dependencyOrder(for: d, apacheCompanionAvailable: true),
                       ["httpd", "mariadb"])
    }

    /// nginx master süreci başlığını yeniden yazdığından `pgrep -x nginx` asla eşleşmez;
    /// süreç kontrolü ada bakan yola düşmeli. httpd bu istisnaya girmemeli.
    func testProcessAliveCheck_NginxUsesNameScan() async {
        let nginxByExactName = await Shell.bashAsync("pgrep -x nginx > /dev/null 2>&1").isSuccess
        let nginxByHelper    = await Shell.isProcessAlive("nginx")
        // Gerçek ölçüt: port dinleniyorsa süreç ayaktadır
        if await Shell.isPortInUseAsync(8080) {
            XCTAssertTrue(nginxByHelper, "nginx :8080 dinliyor ama isProcessAlive bulamadı")
            XCTAssertFalse(nginxByExactName,
                           "pgrep -x nginx beklenmedik şekilde eşleşti — düzeltmenin gerekçesi değişmiş olabilir")
        }
        // httpd yolu değişmemeli
        let httpdByExactName = await Shell.bashAsync("pgrep -x httpd > /dev/null 2>&1").isSuccess
        let httpdByHelper    = await Shell.isProcessAlive("httpd")
        XCTAssertEqual(httpdByExactName, httpdByHelper, "httpd için davranış değişmemeliydi")
    }

    /// Bağımlılığı olmayan sade bir PHP domaini için bile web sunucusu denetlenmeli —
    /// eskiden serviceDependencies boşsa fonksiyon hemen dönüyor, hiçbir denetim yapmıyordu.
    func testDependencyOrder_EmptySelectionStillChecksWebServer() {
        let d = Domain(name: "plain.example.local", platform: .php, webServer: .apache)
        XCTAssertNil(d.serviceDependencies)
        XCTAssertEqual(DomainManager.dependencyOrder(for: d, apacheCompanionAvailable: true),
                       ["httpd"])
    }

    // MARK: - Tünel sahiplik / eşitleme / durdurma
    //
    // Bu bölüm, aynı $HOME'u paylaşan iki BRAMPP kopyasının birbirinin canlı
    // tünelini öldürmesi olayının düzeltmelerini kilitler. Hepsi gerçek makineye
    // DOKUNMADAN koşar: süreç sorgusu, dizin listesi ve mtime enjekte edilir.

    /// Yardımcı — testlerde kayıt kurmak için.
    private func makeTunnel(_ name: String, pid: Int?, state: Tunnel.State,
                            startedAt: Date, url: String? = nil) -> Tunnel {
        Tunnel(domainName: name, origin: "http://127.0.0.1:8080",
               publicURL: url, pid: pid, startedAt: startedAt, state: state)
    }

    // MARK: reconcile — ölü tespiti

    /// `kill(pid,0)` başarısızlığı KESİN sonuçtur: süreç yoksa kayıt ölüdür.
    func testReconcile_DeadWhenProcessGone() {
        let now = Date()
        let table = [
            "live.test": makeTunnel("live.test", pid: 111, state: .active,
                                    startedAt: now, url: "https://a.trycloudflare.com"),
            "gone.test": makeTunnel("gone.test", pid: 222, state: .active,
                                    startedAt: now, url: "https://b.trycloudflare.com"),
        ]
        let dead = TunnelManager.deadCandidates(in: table, now: now, isAlive: { $0 == 111 })
        XCTAssertEqual(dead, ["gone.test"])
    }

    /// PID'i henüz yazılmamış `.starting` kaydı `startLimit`
    /// dolmadan ölü SAYILMAZ — `start` akışı hâlâ sürüyor olabilir.
    func testReconcile_FreshStartingRecordIsNotDead() {
        let now = Date()
        let table = ["boot.test": makeTunnel("boot.test", pid: nil, state: .starting,
                                             startedAt: now.addingTimeInterval(-5))]
        XCTAssertTrue(TunnelManager.deadCandidates(in: table, now: now, isAlive: { _ in true }).isEmpty)
    }

    /// Aynı kayıt beklemenin toplamını aşmışsa takılı kalmıştır — sonsuza kadar
    /// "başlatılıyor" göstermemeli.
    func testReconcile_StuckStartingRecordIsDead() {
        let now = Date()
        let stale = now.addingTimeInterval(-(TunnelManager.startLimit + 1))
        let table = ["stuck.test": makeTunnel("stuck.test", pid: nil, state: .starting, startedAt: stale)]
        XCTAssertEqual(TunnelManager.deadCandidates(in: table, now: now, isAlive: { _ in true }),
                       ["stuck.test"])
    }

    /// Parola denetimi `startLimit`i aşabilir. Kayıt o sırada ölü sayılsaydı kuralı kalkar, süren başlatma siteyi parolasız açardı.
    func testReconcile_PasswordedShareIsNotDeadWhileStarting() {
        let now = Date()
        var share = makeTunnel("magaza.test", pid: nil, state: .starting, startedAt: now.addingTimeInterval(-(TunnelManager.startLimit + 1)))
        share.rule = ShareRule(domain: .php(name: "magaza.test"), user: "misafir", password: "gizli-88")
        XCTAssertTrue(TunnelManager.deadCandidates(in: ["magaza.test": share], now: now, isAlive: { _ in true }).isEmpty)
        XCTAssertEqual(TunnelManager.startConflict(existing: share, now: now), .inProgress, "yerine geçen çağrı parola istemiyorsa da aynısı olurdu")
    }

    /// Zaten `.failed` işaretli kayıt tekrar ölü ilan edilmez — yoksa her turda
    /// yeni bir "paylaşım sona erdi" satırı yazılırdı.
    func testReconcile_FailedRecordIsSkipped() {
        let now = Date()
        let table = ["dead.test": makeTunnel("dead.test", pid: 5, state: .failed("süreç yok"),
                                             startedAt: now.addingTimeInterval(-10_000))]
        XCTAssertTrue(TunnelManager.deadCandidates(in: table, now: now, isAlive: { _ in false }).isEmpty)
    }

    /// `ps -o pid=,comm=` çıktısında yalnızca comm'u cloudflared olan PID doğrulanır;
    /// geri dönüştürülmüş numarada oturan başka bir süreç canlı sayılmaz.
    func testReconcile_ConfirmsIdentityFromPsOutput() {
        let out = " 111 cloudflared\n 222 Google Chrome Helper\n 333 cloudflared\n"
        XCTAssertEqual(TunnelManager.parseCloudflaredPIDs(from: out), [111, 333])
    }

    // MARK: markDead — kuşak (generation) denetimi

    /// GERİLEME TESTİ: `reconcile` ölü listesini `ps` beklemesinden ÖNCE hesaplar,
    /// uygular ise SONRA. O pencerede aynı alan adı yeniden paylaşıma açılırsa eski
    /// karar YENİ kaydı bozmamalı — yoksa geriye pid'i unutulmuş, dosyası silinmiş,
    /// ama internete AÇIK bir tünel kalır.
    func testMarkDead_DoesNotTouchRestartedRecord() {
        let manager = TunnelManager(consoleStore: ConsoleStore())
        let observed = makeTunnel("race.invalid", pid: 111, state: .active,
                                  startedAt: Date(timeIntervalSince1970: 1_000),
                                  url: "https://old.trycloudflare.com")
        // `ps` beklemesi sırasında yeniden başlatılmış YENİ kayıt
        let restarted = makeTunnel("race.invalid", pid: 222, state: .starting,
                                   startedAt: Date(timeIntervalSince1970: 2_000))
        manager.setTunnelsForTesting(["race.invalid": restarted])

        manager.markDead("race.invalid", observed: observed)

        let current = manager.tunnel(for: "race.invalid")
        XCTAssertEqual(current?.pid, 222, "yeni kaydın PID'i unutulmamalıydı")
        XCTAssertEqual(current?.state, .starting, "yeni kayıt ölü işaretlenmemeliydi")
    }

    /// Kayıt DEĞİŞMEMİŞSE karar uygulanır — düzeltme, gerçek ölümleri kaçırmamalı.
    func testMarkDead_AppliesToUnchangedRecord() {
        let manager = TunnelManager(consoleStore: ConsoleStore())
        let record = makeTunnel("dead.invalid", pid: 111, state: .active,
                                startedAt: Date(timeIntervalSince1970: 1_000),
                                url: "https://x.trycloudflare.com")
        manager.setTunnelsForTesting(["dead.invalid": record])

        manager.markDead("dead.invalid", observed: record)

        let current = manager.tunnel(for: "dead.invalid")
        XCTAssertNil(current?.pid)
        XCTAssertNil(current?.publicURL)
        XCTAssertFalse(current?.isLive ?? true)
    }

    /// Kimlik ölçütü: `startedAt` kuşak jetonu + PID.
    func testMarkDead_IdentityPredicate() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = Date(timeIntervalSince1970: 2_000)
        let a = makeTunnel("x", pid: 111, state: .active, startedAt: t0)
        XCTAssertTrue(TunnelManager.deadRecordStillApplies(observed: a, current: a))
        // Aynı kuşak ama PID sonradan yazılmış (yer tutucu → gerçek süreç)
        XCTAssertFalse(TunnelManager.deadRecordStillApplies(
            observed: makeTunnel("x", pid: nil, state: .starting, startedAt: t0), current: a))
        // Yeni kuşak
        XCTAssertFalse(TunnelManager.deadRecordStillApplies(
            observed: a, current: makeTunnel("x", pid: 111, state: .active, startedAt: t1)))
        // Kayıt tamamen silinmiş
        XCTAssertFalse(TunnelManager.deadRecordStillApplies(observed: a, current: nil))
    }

    // MARK: Sahiplik — açılış toparlaması ve çıkış kapatması

    /// Açılış toparlaması BU sürecin tünellerine dokunmaz; sahipsiz olanları öldürür,
    /// süreci olmayan kayıtların yalnızca dosyalarını siler.
    func testReap_SparesOwnedPIDs() {
        let decision = TunnelManager.reapDecision(
            entries: ["mine.test": 111, "orphan.test": 222, "stale.test": 333, "junk.test": nil],
            isAlive: { $0 != 333 },
            owned: [111])
        XCTAssertEqual(decision.kill, ["orphan.test": 222], "yalnızca sahipsiz canlı süreç öldürülür")
        XCTAssertEqual(decision.discard, ["junk.test", "stale.test"])
        XCTAssertNil(decision.kill["mine.test"], "bu sürecin canlı tüneline DOKUNULMAZ")
    }

    /// Sahiplik kaydı PID → dizin anahtarı eşlemesini taşır: çıkışta hangi
    /// `.pid`/`.log` dosyalarının bize ait olduğu ancak böyle bilinir.
    func testOwnership_RegistryTracksKeys() {
        TunnelManager.resetOwnedForTesting()
        defer { TunnelManager.resetOwnedForTesting() }

        TunnelManager.rememberOwned(4242, key: "mine.test")
        XCTAssertTrue(TunnelManager.isOwned(4242))
        XCTAssertEqual(TunnelManager.ownedSnapshot[4242], "mine.test")
        XCTAssertFalse(TunnelManager.isOwned(4243), "başka sürecin PID'i sahiplenilmiş görünmemeli")

        TunnelManager.forgetOwned(4242)
        XCTAssertFalse(TunnelManager.isOwned(4242))
        XCTAssertTrue(TunnelManager.ownedSnapshot.isEmpty)
    }

    /// GERİLEME TESTİ (asıl hatanın çıkış yoluna taşınmış hâli): çıkış kapatması
    /// dizini SÜPÜRMEZ. Sahiplik kaydı boşken tünel dizinindeki yabancı bir kayıt
    /// olduğu gibi durmalı — eski kod onu siler, canlıysa SIGTERM gönderirdi.
    func testExitSweep_LeavesForeignTunnelRecordsAlone() {
        TunnelManager.resetOwnedForTesting()
        let key  = "brampp-unit-test-foreign.invalid"
        let path = PathConfig.tunnelPid(domain: key)
        defer { _ = FileHelper.remove(path) }

        _ = FileHelper.createDirectory(PathConfig.tunnels)
        // Ölü ama var olmayan bir numara: eski süpürme bunu "artık" sayıp dosyayı
        // silerdi. Sinyal gönderilmesi mümkün değil (böyle bir süreç yok).
        XCTAssertTrue(FileHelper.write("999999", to: path))

        TunnelManager.killAllSynchronously(waitForExit: false)

        XCTAssertTrue(FileHelper.exists(path),
                      "çıkış kapatması SAHİPLENİLMEMİŞ bir tünel kaydına dokunmamalı")
    }

    // MARK: stop — SIGTERM → SIGKILL yükseltmesi

    /// Sahte süreç denetimi: gerçek makineye sinyal göndermeden yükseltmeyi sınar.
    private final class FakeProcess {
        var alive = true
        var isCloudflared = true
        /// SIGTERM'i yutuyor mu? (cloudflared'in 30 sn'lik grace-period'ü bunu gerçek yapar)
        var ignoresTerm = false
        var immortal = false
        private(set) var signals: [Int32] = []

        func control() -> TunnelManager.ProcessControl {
            TunnelManager.ProcessControl(
                isAlive: { [self] _ in alive },
                isCloudflared: { [self] _ in isCloudflared },
                signal: { [self] _, sig in
                    signals.append(sig)
                    if immortal { return }
                    if sig == SIGKILL { alive = false }
                    if sig == SIGTERM && !ignoresTerm { alive = false }
                },
                tick: { _ in }
            )
        }
    }

    func testStop_SigtermIsEnough() async {
        let fake = FakeProcess()
        let outcome = await TunnelManager.terminate(pid: 1, control: fake.control(),
                                                    graceSeconds: 0.2, killSeconds: 0.2, step: 0.01)
        XCTAssertEqual(outcome, .terminated)
        XCTAssertEqual(fake.signals, [SIGTERM], "gereksiz yere SIGKILL gönderilmemeli")
        XCTAssertTrue(outcome.isGone)
    }

    /// GERİLEME TESTİ: SIGTERM'i yutan cloudflared SIGKILL ile alınır. Eski kodda
    /// yükseltme YOKTU; 0,4 sn bekleyip yine de "durduruldu" yazıyordu.
    func testStop_EscalatesToSigkill() async {
        let fake = FakeProcess()
        fake.ignoresTerm = true
        let outcome = await TunnelManager.terminate(pid: 1, control: fake.control(),
                                                    graceSeconds: 0.2, killSeconds: 0.2, step: 0.01)
        XCTAssertEqual(outcome, .killed)
        XCTAssertEqual(fake.signals, [SIGTERM, SIGKILL])
        XCTAssertTrue(outcome.isGone, "süreç gerçekten gitti → kayıt ve PID dosyası silinebilir")
    }

    /// GERİLEME TESTİ: hiçbir sinyal işe yaramadıysa BAŞARI BİLDİRİLMEZ. `isGone`
    /// false olduğu sürece `stop` kaydı silmez ve "durduruldu" satırını yazmaz —
    /// yayında olan bir adresin tutamağı kaybolmamalı.
    func testStop_ReportsFailureWhenProcessSurvives() async {
        let fake = FakeProcess()
        fake.immortal = true
        let outcome = await TunnelManager.terminate(pid: 1, control: fake.control(),
                                                    graceSeconds: 0.1, killSeconds: 0.1, step: 0.01)
        XCTAssertEqual(outcome, .survived)
        XCTAssertFalse(outcome.isGone)
        XCTAssertEqual(fake.signals, [SIGTERM, SIGKILL], "yükseltme yine de denenmiş olmalı")
    }

    /// PID geri dönüştürülmüşse HİÇBİR sinyal gönderilmez — başkasının süreci öldürülmez.
    func testStop_NeverSignalsARecycledPID() async {
        let fake = FakeProcess()
        fake.isCloudflared = false
        let outcome = await TunnelManager.terminate(pid: 1, control: fake.control(),
                                                    graceSeconds: 0.1, killSeconds: 0.1, step: 0.01)
        XCTAssertEqual(outcome, .notRunning)
        XCTAssertTrue(fake.signals.isEmpty, "cloudflared olmayan bir PID'e sinyal GÖNDERİLMEZ")
        XCTAssertTrue(outcome.isGone, "bize ait olmayan kayıt temizlenebilir")
    }

    // MARK: stopAll — ölü kayıtlara sahte "durduruldu" satırı yazılmaz

    func testStopAll_SkipsAlreadyFailedRecords() {
        let now = Date()
        let table = [
            "live.test":   makeTunnel("live.test", pid: 1, state: .active, startedAt: now,
                                      url: "https://a.trycloudflare.com"),
            "boot.test":   makeTunnel("boot.test", pid: nil, state: .starting, startedAt: now),
            "dead.test":   makeTunnel("dead.test", pid: nil, state: .failed("süreç yok"), startedAt: now),
        ]
        let targets = TunnelManager.stopTargets(in: table)
        XCTAssertEqual(targets.stop, ["boot.test", "live.test"],
                       "adres bekleyen paylaşım da durdurulabilmeli")
        XCTAssertEqual(targets.discard, ["dead.test"],
                       "ölü kayıt sessizce düşmeli — sahte 'durduruldu' satırı yazılmamalı")
    }

    // MARK: start — aynı ad için eşzamanlı ikinci süreç doğurulmaz

    /// GERİLEME TESTİ: eski kod yalnızca `isLive` durumunda kısa devre yapıyordu;
    /// `.starting` bir kayıt varken ikinci çağrı İKİNCİ bir cloudflared başlatıyor ve
    /// birincisi takipsiz kalıyordu.
    func testStart_SecondCallIsRefusedWhileFirstIsStarting() {
        let now = Date()
        let starting = makeTunnel("x.test", pid: 123, state: .starting,
                                  startedAt: now.addingTimeInterval(-3))
        XCTAssertEqual(TunnelManager.startConflict(existing: starting, now: now), .inProgress)
    }

    func testStart_LiveShareShortCircuits() {
        let now = Date()
        let live = makeTunnel("x.test", pid: 1, state: .active, startedAt: now,
                              url: "https://a.trycloudflare.com")
        XCTAssertEqual(TunnelManager.startConflict(existing: live, now: now), .alreadyLive)
    }

    /// Takılı kalmış `.starting` kaydı yeniden denemeyi SONSUZA KADAR engellememeli;
    /// önce eski süreç kapatılır (`.stale`).
    func testStart_StuckStartingAllowsRetryAfterCleanup() {
        let now = Date()
        let stale = makeTunnel("x.test", pid: 123, state: .starting,
                               startedAt: now.addingTimeInterval(-(TunnelManager.startLimit + 1)))
        XCTAssertEqual(TunnelManager.startConflict(existing: stale, now: now), .stale)
    }

    func testStart_NoRecordOrFailedRecordDoesNotConflict() {
        let now = Date()
        XCTAssertNil(TunnelManager.startConflict(existing: nil, now: now))
        XCTAssertNil(TunnelManager.startConflict(
            existing: makeTunnel("x.test", pid: nil, state: .failed("süreç yok"), startedAt: now),
            now: now))
    }

    // MARK: Sahipsiz log temizliği

    /// PID dosyası olan log'a DOKUNULMAZ (tünel yaşıyor); sahipsiz olan yalnızca
    /// yaş sınırını aşarsa silinir — bugünkü kanıt durur, geçen haftaki gider.
    func testStrandedLogs_OnlyOldOwnerlessLogsAreRemoved() {
        let now = Date()
        let names = ["live.test.pid", "live.test.log", "old.test.log", "recent.test.log"]
        let ages: [String: Date] = [
            "live.test":   now.addingTimeInterval(-30 * 86_400),
            "old.test":    now.addingTimeInterval(-30 * 86_400),
            "recent.test": now.addingTimeInterval(-1 * 86_400),
        ]
        let targets = TunnelManager.strandedLogTargets(names: names, now: now, retentionDays: 7,
                                                       modified: { ages[$0] })
        XCTAssertEqual(targets, ["old.test"])
    }

    /// mtime okunamayan dosya silinmez — bilinmeyen yaş, silme gerekçesi değildir.
    func testStrandedLogs_UnknownAgeIsKept() {
        let targets = TunnelManager.strandedLogTargets(names: ["mystery.test.log"], now: Date(),
                                                       retentionDays: 7, modified: { _ in nil })
        XCTAssertTrue(targets.isEmpty)
    }

    // MARK: Paylaşılan konsol dosyasında süreç kimliği

    /// Dosya adı yalnızca TARİHE bağlı: kurulu uygulama, Xcode derlemesi, XCTest ana
    /// uygulaması ve önizlemeler aynı dosyaya yazar. Satır KİMİN yazdığını söylemeli —
    /// olayın teşhisini bu eksiklik günlerce geciktirdi.
    func testConsoleLogFile_LineIdentifiesTheWritingProcess() {
        let out = ConsoleLogFile.format(date: Date(), level: "INFO", text: "bir\niki",
                                        process: "app 1689")
        for line in out.split(separator: "\n") {
            XCTAssertTrue(line.contains("(app 1689)"), "her satır yazan süreci taşımalı: \(line)")
        }
        // Varsayılan imza da boş olmamalı ve PID içermeli.
        XCTAssertTrue(ProcessRole.signature.contains("\(ProcessInfo.processInfo.processIdentifier)"))
    }

    /// Testler ORTAK ortama yazmamalı — düzeltmenin kalbi bu. Test ana uygulamasında
    /// kapı kapalı olmalı (bu test zaten bir XCTest ana uygulamasında koşuyor).
    func testProcessRole_TestHostMayNotMutateSharedEnvironment() {
        XCTAssertTrue(ProcessRole.isTestHost, "bu süreç bir XCTest ana uygulaması")
        XCTAssertFalse(ProcessRole.mayMutateSharedEnvironment,
                       "test ana uygulaması makinenin ortak durumuna yazmamalı")
        XCTAssertFalse(TunnelManager.reapOrphansAtLaunch(),
                       "test ana uygulaması tünel dizinini toparlamamalı")
    }

    // MARK: - Kaldırma planı: yapılandırma mı, VERİ mi?

    /// Onay diyaloğu tek bir sabit cümleydi: "Paket ve yapılandırma dosyaları silinecek."
    /// Oysa betik `var/mysql`i `rm -rf` ediyordu — geliştiricinin kendi makinesinde
    /// 29 veritabanı. Plan artık veriyi AYRI sınıflandırır ve adıyla söyler.
    func testUninstall_MariaDBReportsTheDataDirectory() {
        let plan = ServiceManager.uninstallPlan(forServiceID: "mariadb", brewPrefix: "/brewtest")
        XCTAssertTrue(plan.destroysData, "mariadb kaldırma VERİ siler")
        XCTAssertEqual(plan.dataPaths, ["/brewtest/var/mysql"])
        XCTAssertTrue(plan.configurationPaths.contains("/brewtest/etc/my.cnf"))
        XCTAssertFalse(plan.configurationPaths.contains("/brewtest/var/mysql"),
                       "veri dizini yapılandırma diye gösterilmemeli")
        XCTAssertEqual(plan.dataWarningKey, "svc.uninstall.dataWarn.databases")
    }

    func testUninstall_PostgresClusterIsData() {
        let plan = ServiceManager.uninstallPlan(forServiceID: "postgresql@17", brewPrefix: "/brewtest")
        XCTAssertTrue(plan.destroysData)
        XCTAssertEqual(plan.dataPaths, ["/brewtest/var/postgresql@17"])
        XCTAssertEqual(plan.configurationPaths, ["/brewtest/etc/postgresql@17"])
        XCTAssertEqual(plan.dataWarningKey, "svc.uninstall.dataWarn.databases")
    }

    /// site-packages kullanıcının pip ile kurduğu HER ŞEYDİR; `opt/` ise brew'un
    /// paket dizini. İkisi aynı kefeye konmamalı.
    func testUninstall_PythonSitePackagesAreData() {
        let plan = ServiceManager.uninstallPlan(forServiceID: "python@3.12", brewPrefix: "/brewtest")
        XCTAssertTrue(plan.destroysData)
        XCTAssertEqual(plan.dataPaths, ["/brewtest/lib/python3.12",
                                        "/brewtest/Frameworks/Python.framework/Versions/3.12"])
        XCTAssertEqual(plan.configurationPaths, ["/brewtest/opt/python@3.12"])
        XCTAssertEqual(plan.dataWarningKey, "svc.uninstall.dataWarn.packages")
    }

    /// Veri silmeyen servislerde EK SÜRTÜNME OLMAMALI — yazarak onay yalnızca
    /// gerçekten kaybedilecek bir şey varken istenir.
    func testUninstall_SafeServicesDestroyNoData() {
        for id in ["httpd", "nginx", "redis", "memcached", "php@8.3", "node@22", "dotnet@8", "cloudflared"] {
            let plan = ServiceManager.uninstallPlan(forServiceID: id, brewPrefix: "/brewtest")
            XCTAssertFalse(plan.destroysData, "\(id) veri silmemeli")
            XCTAssertTrue(plan.dataPaths.isEmpty, "\(id)")
            XCTAssertNil(plan.dataWarningKey, "\(id)")
        }
    }

    /// Betiğe giden SIRA ve KÜME değişmemeli: sınıflandırma eklendi, silinen yollar aynı.
    func testUninstall_ScriptPathsAreUnchangedAndFullyClassified() {
        let plan = ServiceManager.uninstallPlan(forServiceID: "mariadb", brewPrefix: "/brewtest")
        XCTAssertEqual(Array(plan.allPaths.prefix(2)),
                       ["/brewtest/etc/my.cnf", "/brewtest/var/mysql"],
                       "betik sırası korunmalı")
        XCTAssertEqual(Set(plan.allPaths),
                       Set(plan.configurationPaths).union(plan.dataPaths),
                       "her yol tam olarak bir sınıfa düşmeli")
        XCTAssertEqual(plan.allPaths.count, plan.configurationPaths.count + plan.dataPaths.count)
    }

    /// Diyalog ile betik AYRIŞAMAZ: betiğin GERÇEKTEN sildiği/düzenlediği her yol onay
    /// metninde adıyla geçer — ve ölçüm betiğin METNİ üzerinde yapılır.
    ///
    /// Eski hâli totolojikti: aynı plan nesnesinden üretilen mesajı yine o planın
    /// yollarıyla karşılaştırıyordu. Betiğe elle gömülmüş `rm -rf "…/share/phpmyadmin"`
    /// ile `sed -i '' … httpd.conf` ikisi de plan dışındaydı ve test bunu göremiyordu.
    func testUninstall_ScriptTouchesNothingOutsideThePlan() {
        let base = "/brewtest"
        let cases: [(id: String, name: String, brew: String)] = [
            ("mariadb", "MariaDB", "mariadb"),
            ("httpd", "Apache", "httpd"),
            ("nginx", "Nginx", "nginx"),
            ("postgresql@16", "PostgreSQL 16", "postgresql@16"),
            ("python@3.13", "Python 3.13", "python@3.13"),
            ("node@22", "Node.js 22", "node@22"),
            ("redis", "Redis", "redis"),
            ("memcached", "Memcached", "memcached")
        ]
        for c in cases {
            let plan   = ServiceManager.uninstallPlan(forServiceID: c.id, brewPrefix: base)
            let script = ServiceManager.uninstallScript(serviceID: c.id, serviceName: c.name,
                                                        brewName: c.brew, brewPrefix: base)
            let message = plan.confirmationMessage { $0 }   // çeviri yerine anahtarın kendisi

            // 1) Temizlik listesi ile plan aynı kaynaktan gelmeli
            XCTAssertEqual(ServiceManager.uninstallCleanupPaths(forServiceID: c.id, brewPrefix: base),
                           plan.allPaths, "\(c.id): betiğe giden liste planla aynı olmalı")

            // 2) Betiğin sildiği yollar = planın yolları (iki yönlü)
            let removed = doubleQuotedTargets(after: "rm -rf ", in: script)
            XCTAssertEqual(Set(removed), Set(plan.allPaths),
                           "\(c.id): betiğin rm -rf hedefleri planla birebir aynı olmalı")

            // 3) Betiğin `sed -i ''` ile DÜZENLEDİĞİ dosyalar = planın editedPaths'i
            let edited = doubleQuotedTargets(after: "sed -i '' ", in: script)
            XCTAssertEqual(Set(edited), Set(plan.editedPaths),
                           "\(c.id): betiğin düzenlediği dosyalar planda bildirilmeli")

            // 4) Ve hepsi onay metninde adıyla geçmeli
            for path in plan.allPaths + plan.editedPaths {
                XCTAssertTrue(message.contains(path), "\(c.id): \(path) onay metninde yok")
            }
        }
    }

    /// `rm -rf "X"` / `sed -i '' … "X"` gibi satırlardan çift tırnaklı ilk hedefi çıkarır.
    private func doubleQuotedTargets(after marker: String, in script: String) -> [String] {
        script.components(separatedBy: .newlines).compactMap { line -> String? in
            guard let m = line.range(of: marker) else { return nil }
            let rest = line[m.upperBound...]
            guard let open = rest.firstIndex(of: "\"") else { return nil }
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "\"") else { return nil }
            return String(rest[afterOpen..<close])
        }
    }

    /// MariaDB kaldırması phpMyAdmin'in web kökünü siliyor ve httpd.conf'u düzenliyordu;
    /// diyalog ikisini de hiç anmıyordu. Artık ikisi de planda ve metinde.
    func testUninstall_MariaDBDeclaresPhpMyAdminDirAndHttpdConfEdit() {
        let plan = ServiceManager.uninstallPlan(forServiceID: "mariadb", brewPrefix: "/brewtest")
        XCTAssertTrue(plan.configurationPaths.contains("/brewtest/share/phpmyadmin"),
                      "phpMyAdmin web kökü yapılandırma olarak bildirilmeli")
        XCTAssertFalse(plan.dataPaths.contains("/brewtest/share/phpmyadmin"),
                       "paket dizini kullanıcı verisi DEĞİL")
        XCTAssertEqual(plan.editedPaths, ["/brewtest/etc/httpd/httpd.conf"])
        // httpd.conf SİLİNMEZ — sadece düzenlenir. Silme listesinde görünürse felaket olur.
        XCTAssertFalse(plan.allPaths.contains("/brewtest/etc/httpd/httpd.conf"),
                       "httpd.conf rm -rf listesine SIZMAMALI")

        let message = plan.confirmationMessage { $0 }
        XCTAssertTrue(message.contains("svc.uninstall.editedHeader"),
                      "düzenlenen dosyalar ayrı başlıkta gösterilmeli")
    }

    func testUninstall_ConfirmationMessageSeparatesDataFromConfiguration() {
        let maria = ServiceManager.uninstallPlan(forServiceID: "mariadb", brewPrefix: "/brewtest")
            .confirmationMessage { $0 }
        XCTAssertTrue(maria.contains("svc.uninstall.dataHeader"), "VERİ başlığı olmalı")
        XCTAssertTrue(maria.contains("svc.uninstall.dataWarn.databases"),
                      "ne kaybedileceği somut söylenmeli")
        XCTAssertTrue(maria.contains("svc.uninstall.configHeader"))

        let redis = ServiceManager.uninstallPlan(forServiceID: "redis", brewPrefix: "/brewtest")
            .confirmationMessage { $0 }
        XCTAssertFalse(redis.contains("svc.uninstall.dataHeader"),
                       "veri silinmiyorsa VERİ başlığı gösterilmemeli")
        XCTAssertTrue(redis.contains("svc.uninstall.configHeader"))
    }

    /// httpd/nginx kaldırmasında vhost'lar KORUNUR — diyalog bunu da söylemeli.
    /// Önek PARAMETRE: bu test `brew --prefix` çağırmaz, geliştiricinin makinesine bağlı değildir.
    func testUninstall_PreservedPathsAreShown() {
        let plan = ServiceManager.uninstallPlan(forServiceID: "httpd", brewPrefix: "/brewtest")
        XCTAssertEqual(plan.preservedPaths, ["/brewtest/etc/httpd/VirtualHosts"])
        XCTAssertTrue(plan.confirmationMessage { $0 }.contains("/brewtest/etc/httpd/VirtualHosts"))
    }

    /// Plan GERÇEKTEN saf mı? Doküman "dosya sistemine dokunmaz" diyordu ama döndürdüğü
    /// her `PathConfig` sabiti `Shell.brewPrefix` üzerinden gerçek makineye bağlıydı.
    /// Verilen önek dışında hiçbir yol üretilmemeli.
    func testUninstall_PlanIsPureWithRespectToTheGivenPrefix() {
        for id in ["httpd", "nginx", "mariadb", "redis", "php@8.3",
                   "postgresql@17", "node@22", "python@3.12", "dotnet@8"] {
            let plan = ServiceManager.uninstallPlan(forServiceID: id, brewPrefix: "/brewtest")
            for path in plan.allPaths + plan.editedPaths + plan.preservedPaths {
                XCTAssertTrue(path.hasPrefix("/brewtest/"),
                              "\(id): \(path) verilen önekten türemiyor (gerçek brew önekine kaçmış)")
            }
        }
        // Aynı kimlik, farklı önek → farklı yollar. (Sabitlere bağlı olsaydı değişmezdi.)
        let a = ServiceManager.uninstallPlan(forServiceID: "mariadb", brewPrefix: "/opt/a")
        let b = ServiceManager.uninstallPlan(forServiceID: "mariadb", brewPrefix: "/opt/b")
        XCTAssertNotEqual(a.allPaths, b.allPaths)
    }

    /// Veri silen kaldırmalarda onay YAZILARAK verilir (db.deleteConfirm ile aynı fikir).
    func testUninstall_TypedConfirmationRequiresTheServiceName() {
        let plan = ServiceManager.uninstallPlan(forServiceID: "mariadb", brewPrefix: "/brewtest")
        XCTAssertTrue(plan.typedConfirmationMatches("MariaDB", serviceName: "MariaDB"))
        XCTAssertTrue(plan.typedConfirmationMatches("  mariadb ", serviceName: "MariaDB"),
                      "boşluk ve büyük/küçük harf önemsiz")
        XCTAssertFalse(plan.typedConfirmationMatches("", serviceName: "MariaDB"))
        XCTAssertFalse(plan.typedConfirmationMatches("maria", serviceName: "MariaDB"))
        XCTAssertFalse(plan.typedConfirmationMatches("evet", serviceName: "MariaDB"))
    }

    /// Veri silen kaldırma ASLA `.alert`e düşmemeli.
    ///
    /// `.alert`in actions ViewBuilder'ının sunumdan sonra yeniden değerlendirileceği
    /// SwiftUI'da garanti değildir: yazarak onay ya sonsuza dek kapalı bir düğmeye
    /// (MariaDB bir daha kaldırılamaz) ya da sessizce hiçbir şey yapmayan bir tıklamaya
    /// dönüşür. Yazarak onay yalnızca canlı binding'li sheet'te güvenlidir.
    func testUninstall_DataDestroyingServicesUseTheTypedConfirmationSheet() {
        for id in ["mariadb", "postgresql@16", "postgresql@17", "python@3.12", "python@3.13"] {
            let plan = ServiceManager.uninstallPlan(forServiceID: id, brewPrefix: "/brewtest")
            XCTAssertEqual(ServiceRowView.confirmationStyle(for: plan), .typedConfirmationSheet,
                           "\(id): veri silen kaldırma yazarak onay sheet'i kullanmalı")
        }
        // Veri silmeyenlerde EK SÜRTÜNME OLMAMALI — basit uyarı yeterli.
        for id in ["httpd", "nginx", "redis", "memcached", "php@8.3", "node@22", "dotnet@8"] {
            let plan = ServiceManager.uninstallPlan(forServiceID: id, brewPrefix: "/brewtest")
            XCTAssertEqual(ServiceRowView.confirmationStyle(for: plan), .simpleAlert, "\(id)")
        }
    }

    func testUninstall_DialogKeysAreLocalizedInBothLanguages() {
        let keys = ["svc.uninstall.dataHeader", "svc.uninstall.configHeader",
                    "svc.uninstall.editedHeader",
                    "svc.uninstall.preserved", "svc.uninstall.dataWarn.databases",
                    "svc.uninstall.dataWarn.packages", "svc.uninstall.dataWarn.generic",
                    "svc.uninstall.typeToConfirm", "svc.uninstall.dataTitle",
                    "svc.uninstall.mismatch", "svc.uninstall.matched", "svc.uninstall.fieldLabel"]
        for key in keys {
            guard let entry = L10n.catalog[key] else { XCTFail("\(key) katalogda yok"); continue }
            for lang in ["tr", "en"] {
                XCTAssertFalse((entry[lang] ?? "").isEmpty, "\(key) için \(lang) çevirisi boş")
            }
        }
    }

    // MARK: - Apache configtest yorumlama (sihirbaz)

    /// Sihirbaz üç ✅ basıyordu ve 15 denetiminin tamamı geçiyordu; oysa httpd hiç
    /// başlamıyordu. configtest çıktısı SEBEBİYLE birlikte okunmalı — sebep İKİNCİ satırda.
    func testConfigTest_StockSSLConfFailureNamesTheMissingCertificate() {
        let real = """
        AH00526: Syntax error on line 144 of /opt/homebrew/etc/httpd/extra/httpd-ssl.conf:
        SSLCertificateFile: file '/opt/homebrew/etc/httpd/server.crt' does not exist or is empty
        """
        let failure = Diagnostics.configTestFailure(output: real, exitOK: false)
        XCTAssertNotNil(failure, "bu çıktı BAŞARISIZ sayılmalı")
        XCTAssertTrue(failure?.contains("httpd-ssl.conf") ?? false, "hangi dosya söylenmeli")
        XCTAssertTrue(failure?.contains("server.crt") ?? false, "eksik olan şey söylenmeli")
        XCTAssertTrue(failure?.contains("does not exist") ?? false)
    }

    func testConfigTest_SyntaxOKIsNotAFailure() {
        XCTAssertNil(Diagnostics.configTestFailure(output: "Syntax OK\n", exitOK: true))
        // apachectl bazen 0 dönerken uyarı basar; ifade tek başına da yeterli olmalı
        XCTAssertNil(Diagnostics.configTestFailure(output: "Syntax OK\n", exitOK: false))
    }

    /// Uyarı hata değildir — ServerName uyarısı yüzünden geri alma yapılmamalı.
    func testConfigTest_WarningIsNotAFailure() {
        let out = """
        [Mon Aug 10 12:00:00.000000 2026] [alias:warn] [pid 1] AH00671: The Alias directive overlaps
        Syntax OK
        """
        XCTAssertNil(Diagnostics.configTestFailure(output: out, exitOK: true))
    }

    /// Çıktısız bir başarısızlık da başarısızlıktır; nil dönmek "geçerli" demek olurdu.
    func testConfigTest_EmptyOutputFailureIsStillAFailure() {
        XCTAssertNotNil(Diagnostics.configTestFailure(output: "", exitOK: false))
    }

    /// Yeniden başlatılmayan sunucunun nedeni tek satırda okunmalı: Apache onu ikinci satıra, Nginx `[emerg]` satırına,
    /// kitaplığı eksik program dyld satırına yazar.
    func testFailureReason_PicksTheLineThatExplains() {
        let cases = [
            ("AH00526: Syntax error on line 3 of /x/magaza.test.conf:\nInvalid command 'Foo', perhaps misspelled",
             "AH00526: Syntax error on line 3 of /x/magaza.test.conf: Invalid command 'Foo', perhaps misspelled"),
            (#"nginx: [warn] could not open error_log\nnginx: [emerg] unknown directive "servr" in /x.conf:3\nnginx: configuration file /x/nginx.conf test failed"#.replacingOccurrences(of: "\\n", with: "\n"),
             #"nginx: [emerg] unknown directive "servr" in /x.conf:3"#),
            ("dyld[1]: Library not loaded: /opt/pcre2/lib/libpcre2-8.0.dylib\n  Referenced from: <X> /opt/httpd\n  Reason: tried: error", "dyld[1]: Library not loaded: /opt/pcre2/lib/libpcre2-8.0.dylib"),
            ("AH00558: uyarı\nAH00543: httpd: bad user name yok", "AH00543: httpd: bad user name yok"),
            ("AH02297: Cannot access directory '/x/yok/' for log file '/x/yok/a.log' defined at /x.conf:13\nAH00014: Configuration check failed",
             "AH02297: Cannot access directory '/x/yok/' for log file '/x/yok/a.log' defined at /x.conf:13"),
            ("[php:crit] Apache is running a threaded MPM, but your PHP Module is not compiled to be threadsafe.\nAH00013: Pre-configuration failed",
             "[php:crit] Apache is running a threaded MPM, but your PHP Module is not compiled to be threadsafe."),
            ("dyld[1]: Symbol not found: _b\n  Referenced from: <X> /opt/httpd\n  Expected in: <Y> /opt/libz.dylib", "dyld[1]: Symbol not found: _b"),
            ("AH00014: Configuration check failed", "AH00014: Configuration check failed"),
        ]
        for (output, reason) in cases { XCTAssertEqual(Diagnostics.failureReason(in: output), reason) }
        XCTAssertNil(Diagnostics.failureReason(in: " \n"))
        // Nginx "syntax is ok" yazdıktan sonra da düşebilir.
        XCTAssertEqual(Diagnostics.configVerdict(server: "Nginx", output: "the configuration file /x syntax is ok\n[emerg] open() failed\nconfiguration file /x test failed", exitOK: false).level, .fail)
    }

    /// Yeniden başlatma sunucuyu önce durdurur: ayar bozukken brew'a hiç gidilmemeli. Kilit yinelenemez, bu yüzden
    /// yalnızca `controlService` alır; HTTP/2 geçişi `restartAndWait`i kilidin içinden çağırır.
    func testRestart_ChecksTheConfigurationFirst() throws {
        let source = try XCTUnwrap(appSourceFiles().first { $0.path.hasSuffix("/ServiceManager.swift") }?.text)
        func body(_ start: String) throws -> String {
            let rest = source[try XCTUnwrap(source.range(of: start)).upperBound...]
            return String(rest[..<(try XCTUnwrap(rest.range(of: "\n    }\n")).lowerBound)])
        }
        let control = try body("private func controlService(")
        XCTAssertLessThan(try XCTUnwrap(control.range(of: "refusal(of: service)")).lowerBound, try XCTUnwrap(control.range(of: "performControl(")).lowerBound)
        XCTAssertTrue(try body("func ensureWebServerRunning(").contains("if await refusal(of: svc) != nil { return false }"))
        for name in ["func restartAndWait(", "private func performControl(", "func ensureWebServerRunning("] { XCTAssertFalse(try body(name).contains("withConfigWriteLock"), name) }
        for name in ["func updateApachePorts(", "func updateNginxPorts("] {
            let ports = try body(name)
            XCTAssertLessThan(try XCTUnwrap(ports.range(of: "portsNotChanged")).lowerBound, try XCTUnwrap(ports.range(of: "edit.patch(")).lowerBound, name)
            XCTAssertLessThan(try XCTUnwrap(ports.range(of: "edit.undo()")).lowerBound, try XCTUnwrap(ports.range(of: name.contains("Apache") ? "restartApache()" : "restartNginx()")).lowerBound, name)
        }
    }

    // MARK: - 1.7 düzeltmeleri

    /// Devre dışı bırakılan uzantı `php -m`'den düşer. `.ini.disabled` dosyası onun
    /// hâlâ DİSKTE olduğunun kanıtıdır; bu ayrım kaybolursa satır "kurulu değil"e
    /// döner, onay kutusu yerine "Kur" gelir ve pecl "already installed" ile patlar —
    /// uzantıyı arayüzden geri açmanın yolu kalmaz.
    func testDisabledNames_TreatsDisabledFileAsProofOfInstall() {
        let names = PHPExtensionManager.disabledNames(inConfD: [
            "ext-redis.ini.disabled", "ext-xdebug.ini.disabled",
        ])
        XCTAssertEqual(names, ["redis", "xdebug"])
    }

    /// ETKİN uzantı devre dışı sayılmamalı: `.ini` ile `.ini.disabled` karışırsa
    /// isInstalled ile isEnabled birbiriyle çelişir.
    func testDisabledNames_IgnoresEnabledAndUnrelatedFiles() {
        let names = PHPExtensionManager.disabledNames(inConfD: [
            "ext-redis.ini",            // etkin
            "ext-soap.ini.disabled",    // devre dışı
            "php.ini", "ext-.ini.disabled", "50-extension.ini", "README",
        ])
        XCTAssertEqual(names, ["soap"], "yalnızca gerçek .ini.disabled sayılmalı")
    }

    /// Ad çıkarımı yalnızca UÇLARI kırpmalı: içinde "ext-" geçen bir ad bozulmamalı.
    func testDisabledNames_StripsOnlyTheAffixes() {
        XCTAssertEqual(PHPExtensionManager.disabledNames(inConfD: ["ext-my-ext-thing.ini.disabled"]),
                       ["my-ext-thing"])
    }

    // MARK: - Yerinde güncelleme

    /// YER DEĞİŞTİRME her şeyin önünde gelir. Karantinalı bir kalıptan açılan kopyanın
    /// geçici dizini yazılabilir olabilir; oraya kurmak kullanıcının uygulamasını
    /// değiştirmez, yalnızca çöp üretir.
    func testSelfUpdater_TranslocationOutranksWritability() {
        XCTAssertEqual(
            SelfUpdater.blocker(bundlePath: "/private/var/folders/x/AppTranslocation/ABC/d/BRAMPP.app",
                                parentWritable: true, bundleWritable: true),
            .translocated)
    }

    /// Yazılamayan bir hedefte düğme HİÇ gösterilmemeli — kullanıcıyı uygulamadan
    /// ettikten sonra "olmadı" demek, hiç dememekten kötüdür.
    func testSelfUpdater_ReportsUnwritableTarget() {
        XCTAssertEqual(SelfUpdater.blocker(bundlePath: "/Applications/BRAMPP.app",
                                           parentWritable: false, bundleWritable: true),
                       .parentNotWritable)
        XCTAssertEqual(SelfUpdater.blocker(bundlePath: "/Applications/BRAMPP.app",
                                           parentWritable: true, bundleWritable: false),
                       .bundleNotWritable)
        XCTAssertNil(SelfUpdater.blocker(bundlePath: "/Applications/BRAMPP.app",
                                         parentWritable: true, bundleWritable: true))
    }

    /// BOŞLUKLU YOL. Kullanıcı uygulamayı "/Users/x/My Apps" altında tutuyorsa,
    /// tırnaklanmamış bir `mv` yolu ikiye böler ve takas yarıda kalır — geri alınacak
    /// bir şey de bulunmaz.
    func testSelfUpdater_SwapScriptQuotesPathsWithSpaces() {
        let s = SelfUpdater.swapScript(parentPID: 4242,
                                       stagedPath: "/My Apps/.BRAMPP-update-1",
                                       targetPath: "/My Apps/BRAMPP.app",
                                       logPath: "/tmp/my logs/swap.log",
                                       binaryName: "BRAMPP")
        XCTAssertTrue(s.contains("'/My Apps/BRAMPP.app'"), "hedef tırnaklanmalı")
        XCTAssertTrue(s.contains("'/My Apps/.BRAMPP-update-1'"), "hazırlanan kopya tırnaklanmalı")
        XCTAssertTrue(s.contains("'/tmp/my logs/swap.log'"), "log yolu tırnaklanmalı")
    }

    /// Betiğin GERİ ALMA yolu bulunmak zorunda: yeni sürüm açılmazsa eski paket geri
    /// konmalı. Bu kaybolursa hata anında kullanıcı uygulamasız kalır.
    func testSelfUpdater_SwapScriptRollsBackWhenNewVersionDoesNotLaunch() {
        let s = SelfUpdater.swapScript(parentPID: 1, stagedPath: "/A/.new",
                                       targetPath: "/A/BRAMPP.app",
                                       logPath: "/A/log", binaryName: "BRAMPP")
        XCTAssertTrue(s.contains("mv \"$OLD\""), "eski paketi geri koyan bir yol olmalı")
        XCTAssertTrue(s.contains("grep -qF"), "yeni sürümün açıldığı DOĞRULANMALI")
        // Düz metin araması yetmez: betiğin açıklama satırı "set -e"nin NEDEN
        // kullanılmadığını anlatıyor ve o metni içeriyor. Aranan şey DİREKTİF.
        let directives = s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertFalse(directives.contains("set -e"),
                       "set -e, geri alma adımlarına varmadan kabuğu düşürürdü")
        XCTAssertTrue(s.contains("kill -0 1"), "ana sürecin çıkışı beklenmeli")
    }

    // MARK: - Paylaşımın DNS durumu

    private func watched(_ lookup: @escaping (String) -> TunnelManager.DNSAnswer) async -> (asked: [String], tunnel: Tunnel?) {
        let manager = TunnelManager(consoleStore: ConsoleStore())
        let started = Date()
        manager.setTunnelsForTesting(["a.test": makeTunnel("a.test", pid: 1, state: .active, startedAt: started,
                                                           url: "https://x.trycloudflare.com")])
        manager.dnsPause = .zero
        var asked: [String] = []
        manager.lookup = { _, server in asked.append(server); return lookup(server) }
        await manager.watchDNS("a.test", host: "x.trycloudflare.com", started)
        return (asked, manager.tunnel(for: "a.test"))
    }

    /// GERİLEME TESTİ: ad yokken başka bir DNS'e sormak "yok" yanıtını bir dakika önbelleğe
    /// aldırıyordu. 2.07 bu yüzden adresi 45 saniye bekleyip yine de açılmadan veriyordu.
    func testShareDNS_AsksOthersOnlyAfterCloudflarePublishes() async {
        var early = 3
        let (asked, tunnel) = await watched { server in
            if server == TunnelManager.authority { early -= 1; return early < 0 ? .found : .missing }
            return server == DNSServer.google.rawValue ? .missing : .found
        }
        XCTAssertEqual(asked.prefix(4), [TunnelManager.authority, TunnelManager.authority, TunnelManager.authority, TunnelManager.authority])
        XCTAssertFalse(asked.dropFirst(4).contains(TunnelManager.authority))
        XCTAssertEqual(tunnel?.isPublished, true)
        XCTAssertEqual(tunnel?.dns, [.thisMac: true, .cloudflare: true, .openDNS: true, .google: false])
    }

    /// Yetkili sunucuya sorulamayan ağda adresi gören ilk DNS haber verir; tek kayıp yanıt ise beklemeyi bitirmez.
    func testShareDNS_FallsBackWhenTheAuthorityIsUnreachable() async {
        let blocked = await watched { $0 == TunnelManager.authority ? .unreachable : .found }
        XCTAssertEqual(blocked.asked.filter { $0 == TunnelManager.authority }.count, 5)
        XCTAssertEqual(blocked.tunnel?.isPublished, true)

        var answers: [TunnelManager.DNSAnswer] = [.unreachable, .missing, .unreachable, .missing, .found]
        let lossy = await watched { $0 == TunnelManager.authority ? answers.removeFirst() : .found }
        XCTAssertTrue(answers.isEmpty, "kayıp bir yanıt beklemeyi bitirdi")
        XCTAssertEqual(lossy.tunnel?.isPublished, true)
    }

    /// Zaman aşımı ve geri çevrilen soru "ad yok" demek DEĞİLDİR.
    func testShareDNS_ReadsDigOutput() {
        let header = ";; ->>HEADER<<- opcode: QUERY, status: %@, id: 8339\n;; flags: qr aa rd; QUERY: 1, ANSWER: 0\n"
        XCTAssertEqual(TunnelManager.answer(in: String(format: header, "NOERROR")
            + "x.trycloudflare.com.\t300\tIN\tA\t104.16.231.132\n"), .found)
        XCTAssertEqual(TunnelManager.answer(in: String(format: header, "NOERROR")), .missing)
        XCTAssertEqual(TunnelManager.answer(in: String(format: header, "NXDOMAIN")), .missing)
        XCTAssertEqual(TunnelManager.answer(in: String(format: header, "REFUSED")), .unreachable)
        XCTAssertEqual(TunnelManager.answer(in: ";; connection timed out; no servers could be reached\n"), .unreachable)
        XCTAssertEqual(TunnelManager.answer(in: ""), .unreachable)
    }

    // MARK: - Alias sırası

    /// Apache Alias'ları yazıldıkları sırada dener ve eğik çizgisiz olan (`/phpmyadmin`)
    /// eğik çizgilinin ÖNEKİDİR: önce yazılırsa ikincisi hiç eşleşmez ve `configtest`
    /// AH00671 verir. Şablon bir kez bu sırayla yayınlandı; sıra burada sabitlenir.
    func testAliasOrder_TemplatesPutTheSlashedAliasFirst() throws {
        for (config, prefix) in [(VHostTemplates.phpmyadminConfig(), "/phpmyadmin"),
                                 (VHostTemplates.adminerApacheConfig(), "/adminer")] {
            // Yorumlar atlanır: şablonun kendi açıklaması "Alias" kelimesini geçiriyor.
            let lines = config.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("#") }
            let slashed = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("Alias \(prefix)/ ") }, prefix)
            let bare    = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("Alias \(prefix) ") }, prefix)
            XCTAssertLessThan(slashed, bare, "\(prefix): eğik çizgisiz Alias önce geliyor")
        }
    }

    // MARK: - phpMyAdmin ve Adminer yalnızca bu Mac'ten

    /// Kural KLASÖRDE durmalı ve başka bir `Require` onun yerine geçmemeli: adrese bağlıyken
    /// `/phpmyadmin/index.php/` yazan ağdaki herkes giriyordu.
    func testDatabaseTools_ApacheRuleSitsOnTheDirectory() {
        let rule = VHostTemplates.localBrowserOnly
        for needed in ["<RequireAll>", "Require local", "-z %{HTTP:Cf-Ray} && -z %{HTTP:X-Forwarded-For}", "%{HTTP_HOST} =~"] {
            XCTAssertTrue(rule.contains(needed), needed)
        }
        XCTAssertFalse(rule.contains("granted"))

        for config in [VHostTemplates.phpmyadminConfig(), VHostTemplates.adminerApacheConfig()] {
            let parts = config.components(separatedBy: rule)
            XCTAssertEqual(parts.count, 2)
            XCTAssertTrue(parts[1].hasPrefix("\n</Directory>"), "kural <Directory> içinde değil")
            XCTAssertFalse(parts.contains { $0.contains("Require local") || $0.contains("granted") })
        }
    }

    /// nginx `if`i iç konuma devretmez: kural her aracın kendi konumunda da içindeki `.php`
    /// konumunda da ilk satır olmalı.
    func testDatabaseTools_NginxRuleIsInEveryLocation() {
        let config = NginxConfigManager.buildMainConfig(sslAvailable: true, adminerAvailable: true)
        XCTAssertTrue(config.contains("$brampp_outsider {\n        default      1;"))

        let lines = config.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let tools = lines.indices.filter { ["location /phpmyadmin {", "location /adminer {"].contains(lines[$0]) }
        XCTAssertEqual(tools.count, 4)      // iki sunucu bloğunda iki araç
        let rule = "allow 127.0.0.1; allow ::1; deny all; if ($brampp_outsider) { return 403; }"
        for i in tools {
            XCTAssertEqual(lines[i + 1], rule)
            XCTAssertEqual(Array(lines[(i + 4)...(i + 5)]), ["location ~ \\.php$ {", rule])
        }
    }

    // MARK: - MariaDB root parolası

    /// Parola hangi giriş yönteminde olursa olsun görülmeli; görülmezse sormadan silinir.
    func testMariaDBRoot_RecognizesAPasswordInEveryLoginMethod() {
        let native = #""plugin":"mysql_native_password","authentication_string""#
        for (priv, expected) in [
            // Yeni kurulum: parola yok, yalnızca unix soketi
            (#"{\#(native):"invalid","auth_or":[{},{"plugin":"unix_socket"}]}"#, false),
            (#"{\#(native):""}"#, false),
            (#"{\#(native):"*943B7A4E"}"#, true),
            (#"{"plugin":"unix_socket","auth_or":[{\#(native):"*943B7A4E"},{}]}"#, true),
            ("okunamayan kayıt", true)
        ] {
            XCTAssertEqual(MySQLClient.hasPassword(priv), expected, priv)
        }
    }

    // MARK: - .NET şablonu

    /// Şablon dolu klasöre kurulmaz: `Program.cs` ve `appsettings.json` eziliyordu.
    func testDotnetStart_NeverPutsTheTemplateOverExistingFiles() {
        let plain = "dotnet run --no-launch-profile"
        XCTAssertEqual(DomainManager.dotnetStart(files: [], command: plain), .template)
        XCTAssertEqual(DomainManager.dotnetStart(files: [".git", ".env"], command: nil), .template)
        XCTAssertEqual(DomainManager.dotnetStart(files: ["Magaza.sln", "src"], command: plain), .refuse)
        XCTAssertEqual(DomainManager.dotnetStart(files: ["Magaza.sln", "src"], command: "dotnet run"), .refuse)
        XCTAssertEqual(DomainManager.dotnetStart(files: ["Uygulama.dll", "appsettings.json"], command: nil), .refuse)
        XCTAssertEqual(DomainManager.dotnetStart(files: ["Magaza.sln", "src"], command: "dotnet run --no-launch-profile --project src/Web"), .run)
        XCTAssertEqual(DomainManager.dotnetStart(files: ["App.fsproj"], command: plain), .run)
    }

    // MARK: - Site grupları

    /// Ana alan adı listede yoksa kardeşler birleşmez; adı yalnızca benzeyen site gruba girmez.
    func testSiteRows_PutSubdomainsUnderTheShortestListedDomain() {
        let names = ["demo.magaza.test", "blog.test", "api.magaza.test", "v2.api.magaza.test", "magaza.test",
                     "a.yok.test", "b.yok.test", "eskimagaza.test"]
        let rows = SiteRow.rows(of: names.map { Domain(name: $0, platform: .php) })
        // Alt alan adı girintili; noktalı virgül grubun sonu
        XCTAssertEqual(rows.map { ($0.isSubdomain ? "  " : "") + $0.domain.name + ($0.isLast ? ";" : "") },
                       ["magaza.test", "  demo.magaza.test", "  api.magaza.test", "  v2.api.magaza.test;",
                        "blog.test;", "a.yok.test;", "b.yok.test;", "eskimagaza.test;"])
    }

    /// Süreç denetimi DÜZENLİ İFADE olmamalı. `pgrep -f` deseni ERE sayar; yolunda
    /// `+` gibi bir metakarakter olan bir kullanıcıda eşleşme tutmaz ve BAŞARILI bir
    /// güncelleme geri alınırdı.
    func testSelfUpdater_MatchesProcessLiterallyNotAsRegex() {
        let s = SelfUpdater.swapScript(parentPID: 1, stagedPath: "/A/.new",
                                       targetPath: "/A/C++ Tools/BRAMPP.app",
                                       logPath: "/A/log", binaryName: "BRAMPP")
        // Betiğin açıklaması `pgrep -f`in NEDEN kullanılmadığını anlatıyor ve o metni
        // içeriyor; aranan şey açıklama değil, ÇALIŞTIRILAN komut.
        let code = s.split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            .joined(separator: "\n")
        XCTAssertFalse(code.contains("pgrep"), "regex tabanlı eşleşme kullanılmamalı")
        XCTAssertTrue(code.contains("grep -qF"), "düz metin eşleşmesi kullanılmalı")
    }

    /// Geri alma hedefi ÖNCE SİLMEMELİ. `rm -rf` + `mv` sırası, aralarında hiçbir
    /// uygulamanın bulunmadığı bir pencere açar; betik o an ölürse kullanıcıda
    /// çalışan kopya kalmaz.
    func testSelfUpdater_RollbackRenamesRatherThanDeletingTheTarget() {
        let s = SelfUpdater.swapScript(parentPID: 1, stagedPath: "/A/.new",
                                       targetPath: "/A/BRAMPP.app",
                                       logPath: "/A/log", binaryName: "BRAMPP")
        XCTAssertFalse(s.contains("rm -rf '/A/BRAMPP.app'\n"),
                       "hedef doğrudan silinmemeli")
        XCTAssertTrue(s.contains("'/A/BRAMPP.app'.brampp-failed"),
                      "geri alma, hedefi yana alarak yapılmalı")
    }

    /// Açılışın SÜREKLİLİĞİ denetlenmeli. İlk görünmeyle yetinilirse, açılışta çöken
    /// bir sürüm geri dönüş kopyasını yarım saniyede sildirir ve kullanıcı her
    /// açılışta düşen bir uygulamayla, geri dönecek hiçbir şey olmadan kalır.
    func testSelfUpdater_WaitsForTheNewVersionToStayAlive() {
        let s = SelfUpdater.swapScript(parentPID: 1, stagedPath: "/A/.new",
                                       targetPath: "/A/BRAMPP.app",
                                       logPath: "/A/log", binaryName: "BRAMPP")
        XCTAssertEqual(s.components(separatedBy: "grep -qF").count - 1, 2,
                       "biri ilk görünme, biri ayakta kalma denetimi olmak üzere iki tur")
        XCTAssertTrue(s.contains("seen=0"), "ayakta kalmayan sürüm başarısız sayılmalı")
    }

    /// Betiğe gömülen HİÇBİR yol tırnaksız kalmamalı: `$` taşıyan bir klasör adı
    /// kabuk tarafından genişletilir ve betik ilk satırında sözdizimi hatasıyla ölür.
    func testSelfUpdater_NeverEmbedsAnUnquotedPath() {
        let s = SelfUpdater.swapScript(parentPID: 1, stagedPath: "/A/.new",
                                       targetPath: "/Uyg $HOME/BRAMPP.app",
                                       logPath: "/A/log", binaryName: "BRAMPP")
        XCTAssertFalse(s.contains("takas başlıyor: /Uyg $HOME"),
                       "yol çift tırnaklı metnin İÇİNE gömülmemeli")
        XCTAssertTrue(s.contains("'/Uyg $HOME/BRAMPP.app'"), "yol tek tırnakla korunmalı")
    }

    // MARK: - Homebrew paket güncellemeleri

    /// Gerçek `brew outdated --formula --json=v2` çıktısının biçimi. Sabitlenen paket listeye
    /// GİRMEZ: kullanıcı onu bilerek tutuyor, brew de yükseltmez.
    func testBrewOutdated_ReadsTheJSONAnswer() throws {
        let json = """
        {"formulae":[
          {"name":"httpd","installed_versions":["2.4.70"],"current_version":"2.4.72","pinned":false,"pinned_version":null},
          {"name":"shivammathur/php/php@8.1","installed_versions":["8.1.33","8.1.34"],"current_version":"8.1.35","pinned":false,"pinned_version":null},
          {"name":"redis","installed_versions":["8.0.1"],"current_version":"8.12.2","pinned":true,"pinned_version":"8.0.1"}
        ],"casks":[]}
        """
        let p = try XCTUnwrap(BrewUpdates.parseOutdated(json))
        XCTAssertEqual(p, [.init(name: "httpd", current: "2.4.70", latest: "2.4.72"),
                           .init(name: "shivammathur/php/php@8.1", current: "8.1.33, 8.1.34", latest: "8.1.35")])
        XCTAssertEqual(p[1].formula, "php@8.1", "tap öneki eşleşmeyi bozmamalı")
    }

    /// Okunamayan yanıt "her şey güncel" DEMEK DEĞİLDİR.
    func testBrewOutdated_AnUnreadableAnswerIsNotUpToDate() {
        XCTAssertNil(BrewUpdates.parseOutdated(""))
        XCTAssertNil(BrewUpdates.parseOutdated("Error: Cannot download non-corrupt formula.jws.json"))
        XCTAssertEqual(BrewUpdates.parseOutdated(#"{"formulae":[],"casks":[]}"#), [])
    }

    /// Gerçek `brew upgrade --dry-run --formula mariadb` çıktısı: bağımlılıklar istenen paketten
    /// ÖNCE gelir. Sabitlenen ve kullanımdan kalkan paketlerin listesi plana girmemeli.
    func testBrewPreview_ListsEveryPackageThatWillChange() {
        let out = """
        ==> Would install 1 dependency:
        libyeni 2.1 (300KB)
        ==> Would upgrade 3 dependencies:
        simdjson  5.1.1    -> 5.5.0
        xz        5.8.4    -> 5.8.5
        groonga   16.1.5_2 -> 16.2.0_1
        ==> Would run `brew cleanup` which has not been run in the last 30 days
        Disable this behaviour by setting `HOMEBREW_NO_INSTALL_CLEANUP=1`.
        Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
        ==> Would upgrade 1 requested outdated package
        mariadb 13.0.2_1 -> 13.1.2_1 (64.2MB)
        ==> Would upgrade 1 dependent
        php@8.3 8.3.36_1 -> 8.3.38 (21.8MB)
        ==> 1 Pinned formula
        redis 8.0.1 -> 8.12.2
        ==> 1 Deprecated or disabled package
        node@22 (deprecated)
        ==> 1 homebrew/core formula that would build from source
        groonga
        """
        let p = BrewUpdates.parsePreview(out)
        XCTAssertEqual(p.packages.map(\.name), ["libyeni", "simdjson", "xz", "groonga", "mariadb", "php@8.3"])
        XCTAssertEqual(p.packages[0], .init(name: "libyeni", current: "", latest: "2.1"))
        XCTAssertEqual(p.packages[4], .init(name: "mariadb", current: "13.0.2_1", latest: "13.1.2_1"))
        XCTAssertEqual(p.builtFromSource, ["groonga"])
        XCTAssertEqual(p.dependents, ["php@8.3"], "brew bunun kendi bağımlılıklarını yazmaz, ayrıca sorulmalı")
        XCTAssertEqual(BrewUpdates.parsePreview("bambaşka bir biçim\n"), .init())
    }

    /// Dökümün yazamadığı üç şey bilinir ve söylenir, uyarılar atlanır; başka her ileti yedeği başarısız yapar.
    func testDumpGaps_SeparateTheKnownFromTheFatal() {
        let bilinen = MySQLClient.DumpGaps("""
        WARNING: option --ssl-verify-server-cert is disabled, because of an insecure passwordless login.
        Warning: /opt/homebrew/opt/mariadb/bin/mariadb-dump: unknown variable 'loose-x=1'
        mariadb-dump: Couldn't execute 'SHOW FIELDS FROM `eski`': View 'a.eski' references invalid table(s) (1356)
        mariadb-dump: Cannot use --dump-history for table `tv` with transaction-precise history
        mariadb-dump: Couldn't execute 'SHOW FUNCTION STATUS WHERE Db = 'a'': Column count of mysql.proc is wrong. Expected 22, found 21. Please use mariadb-upgrade to fix this error (1805)

        """)
        XCTAssertEqual(bilinen.skipped.count, 1)
        XCTAssertEqual(bilinen.history, ["tv"])
        XCTAssertTrue(bilinen.routines)
        XCTAssertEqual(bilinen.fatal, [])

        for ileti in ["mariadb-dump: Error 145: Table './a/t' is marked as crashed",
                      "mariadb-dump: Couldn't execute 'show events': Column count of mysql.event is wrong (1805)"] {
            XCTAssertEqual(MySQLClient.DumpGaps(ileti).fatal, [ileti])
        }
        XCTAssertEqual(MySQLClient.DumpGaps(""), MySQLClient.DumpGaps("\n"))
    }

    /// `my.cnf`teki `[client] default-character-set=utf8` dökümü de bağlar ve emojileri sessizce `?` yapar.
    func testEveryDump_ForcesUTF8() throws {
        let dokenler = try appSourceFiles().filter { $0.text.contains("\"--single-transaction\", \"--routines\"") || $0.text.contains("\"mysqldump -u") }
        XCTAssertEqual(dokenler.count, 3, "yükseltme yedeği, MCP dışa aktarımı, Veritabanı sekmesi")
        for dosya in dokenler {
            // Seçenek DÖKÜM komutunun kendisinde aranır: aynı dosyalardaki sorgu ve geri yükleme de onu içerir.
            XCTAssertNotNil(dosya.text.range(of: #"("--default-character-set=utf8mb4", "--(comments|single-transaction)"|mysqldump -u root --default-character-set=utf8mb4 )"#,
                                             options: .regularExpression), dosya.path)
        }
    }

    /// Site hangi paketten çalışıyorsa o: ayarda Python 3.13 yazsa da venv 3.12'yle kurulmuş olabilir.
    func testRuntimeKegs_ComeFromTheFilesInUse() {
        XCTAssertEqual(NativeProcessManager.runtimeKegs(in: """
        p501
        ftxt
        n/bin/bash
        p502
        ftxt
        n/opt/homebrew/Cellar/python@3.12/3.12.16/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python
        ftxt
        n/opt/homebrew/Cellar/openssl@3/3.6.0/lib/libssl.3.dylib
        ftxt
        n/Users/ben/Sites/a.local/venv/lib/python3.12/site-packages/x.so
        """), [.init(formula: "python@3.12", version: "3.12.16")])
        XCTAssertEqual(NativeProcessManager.runtimeKegs(in: "n/usr/local/Cellar/dotnet/10.0.101/libexec/dotnet\nn/usr/local/Cellar/node@22/22.1.0/bin/node"),
                       [.init(formula: "dotnet", version: "10.0.101"), .init(formula: "node@22", version: "22.1.0")])
        XCTAssertEqual(NativeProcessManager.runtimeKegs(in: "n/Users/ben/.nvm/versions/node/v22.1.0/bin/node\nn/opt/homebrew/Cellar/node-build/5.4/bin/x"), [],
                       "Homebrew dışındaki Node'u brew yükseltmesi değiştirmez")
    }

    func testBrewReason_ShowsTheErrorNotTheProgress() {
        XCTAssertEqual(BrewUpdates.reason(output: "Updated 2 taps", error: "==> Updating Homebrew...\nError: Fetching /opt/homebrew failed!\nson satır"),
                       "Fetching /opt/homebrew failed!")
        XCTAssertEqual(BrewUpdates.reason(output: "", error: "Komut zaman aşımına uğradı"), "Komut zaman aşımına uğradı")
        XCTAssertEqual(BrewUpdates.reason(output: "", error: ""), "")
    }

    /// Asıl mesele: 49 paketlik bir listede `httpd` ile `jadx` aynı yerde duruyordu.
    /// Yönetilen / bağımlılık / diğer ayrımı bunu çözüyor.
    func testBrewSplit_SeparatesManagedFromNoise() {
        let pkgs = ["httpd", "apr-util", "jadx"].map { BrewUpdates.Package(name: $0, current: "1", latest: "2") }
        let s = BrewUpdates.split(pkgs, managed: ["httpd"], dependencies: ["apr-util"])
        XCTAssertEqual(s.managed.map(\.name), ["httpd"])
        XCTAssertEqual(s.related.map(\.name), ["apr-util"])
        XCTAssertEqual(s.other.map(\.name),   ["jadx"], "BRAMPP'ın dokunmadığı paket ayrı durmalı")
    }

    /// Yönetilen ad listesi KATALOGDAN türetilmeli; elle yazılan bir liste katalog
    /// büyüdüğünde sessizce eksik kalırdı.
    func testBrewManagedNames_ComeFromTheServiceCatalogue() {
        let names = BrewUpdates.managedNames(services: Service.defaultServices)
        XCTAssertTrue(names.contains("httpd"))
        XCTAssertTrue(names.contains("mariadb"))
        XCTAssertFalse(names.contains("jadx"))
    }

    /// `php@8.5`, `php`in takma adıyken kurulduysa `php` paketini yükseltmek onu 8.6 yapar ve
    /// 8.5'i ortadan kaldırır. Yükseltme BAŞLATILAMAMALI ve çıkış yolu yazılmalı.
    func testBrewUpdate_NeverReplacesAVersionedService() throws {
        let php85 = try XCTUnwrap(Service.defaultServices.first { $0.id == "php@8.5" })
        let alias = PathConfig.Keg(formula: "php", version: "8.5.8")
        let to86  = [BrewUpdates.Package(name: "php", current: "8.5.8", latest: "8.6.1")]
        let to859 = [BrewUpdates.Package(name: "php", current: "8.5.8", latest: "8.5.9")]

        XCTAssertEqual(BrewUpdates.update(for: php85, keg: alias, in: to86)?.latest, "8.6.1", "satırda işaret görünmeli")
        XCTAssertEqual(BrewUpdates.replacement(by: to86, services: [php85], kegs: ["php@8.5": alias]),
                       .replaces(service: "PHP 8.5", package: "php", version: "8.6.1",
                                 command: "brew services stop php && brew install php@8.5"))
        XCTAssertNil(BrewUpdates.replacement(by: to859, services: [php85], kegs: ["php@8.5": alias]))
        // brew önizlemede takma adı yazarsa da yakalanmalı.
        XCTAssertNotNil(BrewUpdates.replacement(by: [.init(name: "php@8.5", current: "8.5.8", latest: "8.6.1")],
                                                services: [php85], kegs: ["php@8.5": alias]))

        // Kendi paketinden çalışan 8.5 için `php`in ne yaptığı önemsizdir.
        let own = PathConfig.Keg(formula: "php@8.5", version: "8.5.13")
        XCTAssertNil(BrewUpdates.update(for: php85, keg: own, in: to86))
        XCTAssertNil(BrewUpdates.replacement(by: to86, services: [php85], kegs: ["php@8.5": own]))

        // Süreci olmayan bir çalışma ortamında durdurulacak bir şey yok.
        let net10 = try XCTUnwrap(Service.defaultServices.first { $0.id == "dotnet@10" })
        XCTAssertEqual(BrewUpdates.replacement(by: [.init(name: "dotnet", current: "10.0.1", latest: "11.0.0")],
                                               services: [net10], kegs: ["dotnet@10": .init(formula: "dotnet", version: "10.0.1")]),
                       .replaces(service: net10.name, package: "dotnet", version: "11.0.0", command: "brew install dotnet@10"))
    }

    func testStaysOnLine_ComparesWholeNumbers() {
        func service(_ id: String) -> Service { Service(id: id, name: id, category: .database, type: .brewService) }
        XCTAssertTrue(BrewUpdates.staysOnLine(service("mariadb"), version: "13.1.2_1"))
        XCTAssertTrue(BrewUpdates.staysOnLine(service("postgresql@17"), version: "17.7"))
        XCTAssertFalse(BrewUpdates.staysOnLine(service("python@3.1"), version: "3.12.4"), "3.1, 3.12 değildir")
        XCTAssertFalse(BrewUpdates.staysOnLine(service("dotnet@10"), version: "11.0.100"))
    }

    /// `mariadb-upgrade` yalnızca ilk iki sayı değişince gerekir (13.0 → 13.1). Not yoksa karar verilmez.
    func testTablesAreOlder_OnlyAcrossAReleaseLine() {
        XCTAssertTrue(BrewUpdates.tablesAreOlder("13.0.2-MariaDB", than: "13.1.2_1"))
        XCTAssertTrue(BrewUpdates.tablesAreOlder("9.9.1-MariaDB", than: "13.0.2"), "sayı olarak karşılaştırılmalı")
        XCTAssertFalse(BrewUpdates.tablesAreOlder("13.1.1-MariaDB", than: "13.1.2_1"))
        XCTAssertFalse(BrewUpdates.tablesAreOlder("13.1.2-MariaDB", than: "13.0.2"))
        XCTAssertFalse(BrewUpdates.tablesAreOlder(nil, than: "13.1.2_1"))
        XCTAssertFalse(BrewUpdates.tablesAreOlder("", than: "13.1.2_1"))
    }

    /// `brew upgrade` bağımsız değişkensiz ÇAĞRILMAMALI (her paketi yükseltirdi) ve denetim
    /// önce listeyi yenilemeli (yoksa haftalarca "güncel" der).
    func testBrewUpdates_AlwaysNamesPackagesAndRefreshesTheList() throws {
        let kaynak = try XCTUnwrap(appSourceFiles().first { $0.path.hasSuffix("/BrewUpdatesManager.swift") }?.text)
        XCTAssertTrue(kaynak.contains(#"arguments: ["update"]"#))
        XCTAssertTrue(kaynak.contains(#"["upgrade", "--dry-run", "--formula"] + next"#) && kaynak.contains("while !next.isEmpty {"))
        XCTAssertTrue(kaynak.contains("if !plan.names.isEmpty {\n            log(key: \"log.brew.upgrading\""))
    }

    // MARK: - Yükseltmenin bozduğu paketler

    /// Tek mimarili bir Mach-O dosyasının başı: 32 baytlık başlık ve kütüphane komutları.
    private func machO(_ commands: [(command: UInt32, path: String)]) -> Data {
        func word(_ n: UInt32) -> Data { withUnsafeBytes(of: n.littleEndian) { Data($0) } }
        let body = commands.map { item -> Data in
            var name = Data(item.path.utf8) + [0]; while name.count % 8 != 0 { name.append(0) }
            return word(item.command) + word(UInt32(24 + name.count)) + word(24) + word(0) + word(0) + word(0) + name
        }.reduce(Data(), +)
        return word(0xFEED_FACF) + word(0) + word(0) + word(2) + word(UInt32(commands.count)) + word(UInt32(body.count)) + word(0) + word(0) + body
    }

    /// Zorunlu kütüphanelerden biri yoksa program açılmaz; zayıf bağlananın eksikliği engel değildir.
    func testKegLibraries_ReadOnlyWhatIsNeededToStart() throws {
        let a = "/opt/homebrew/opt/simdjson/lib/libsimdjson.36.dylib", b = "/usr/lib/libSystem.B.dylib", zayif = "/opt/homebrew/opt/x/lib/libx.1.dylib"
        let header = machO([(0xC, a), (0x8000_0018, zayif), (0x8000_001F, b)])
        XCTAssertEqual(KegLibraries.required(in: header), [a, b])
        XCTAssertEqual(KegLibraries.required(in: header.prefix(70)), [], "yarım dosya çökertmemeli")
        for other in [Data(), Data("#!/bin/sh\n".utf8), Data(repeating: 0xFF, count: 64)] { XCTAssertEqual(KegLibraries.required(in: other), []) }
        XCTAssertEqual(KegLibraries.package(of: a, brewPrefix: "/opt/homebrew"), "simdjson")
        XCTAssertEqual(KegLibraries.package(of: "/opt/homebrew/Cellar/openssl@4/4.1.1/lib/libssl.4.dylib", brewPrefix: "/opt/homebrew"), "openssl@4")
        XCTAssertNil(KegLibraries.package(of: b, brewPrefix: "/opt/homebrew"))
        // Kendi elimizle kurulan başlık yetmez: gerçek bir program da okunabilmeli.
        let program = try Data(contentsOf: XCTUnwrap(Bundle.main.executableURL), options: .alwaysMapped).prefix(1 << 20)
        XCTAssertTrue(KegLibraries.required(in: Data(program)).contains(b))
    }

    func testKegLibraries_ScanTheInstalledKeg() throws {
        let base = try brewTree(dirs: ["Cellar/node@22/22.1.0/bin", "Cellar/node@22/22.1.0/share", "Cellar/node@22/22.1.0/lib"], links: ["opt/node@22": "../Cellar/node@22/22.1.0"])
        let keg = base + "/Cellar/node@22/22.1.0", needed = "\(base)/opt/simdjson/lib/libsimdjson.36.dylib"
        try machO([(0xC, needed), (0xC, "/usr/lib/libc++.1.dylib")]).write(to: URL(fileURLWithPath: keg + "/bin/node"))
        try machO([(0xC, "\(base)/opt/uv/lib/libuv.1.dylib")]).write(to: URL(fileURLWithPath: keg + "/lib/libnode.dylib"))
        try machO([(0xC, "\(base)/opt/belge/lib/x.dylib")]).write(to: URL(fileURLWithPath: keg + "/share/ornek"))
        XCTAssertEqual(KegLibraries.required(by: "node@22", brewPrefix: base), [needed, "\(base)/opt/uv/lib/libuv.1.dylib"])
        XCTAssertEqual(KegLibraries.required(by: "kurulu-degil", brewPrefix: base), [])
    }

    /// `brew linkage` aynı işi yapar ama Homebrew'u kalıcı olarak geliştirici kipine alır: sonraki `brew update`
    /// kullanıcıya kararlı sürüm yerine geliştirme sürümünü kurardı.
    func testBrew_DeveloperCommandsAreNeverRun() throws {
        for file in try appSourceFiles() {
            let code = file.text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            for word in ["\"linkage\"", "brew linkage", "brew ruby", "brew irb"] { XCTAssertFalse(code.contains(word), "\(file.path): \(word)") }
        }
    }

    /// Kütüphanenin yeni paketi açılmadan kimin bozulacağı bilinir: aranan yol arşivde ya vardır ya yoktur.
    func testKegLibraries_CompareTheInstalledPathWithTheNewBottle() async throws {
        let base = try brewTree(files: ["Cellar/py/3.1/Frameworks/P.framework/Versions/3.1/P"], links: ["opt/py": "../Cellar/py/3.1", "Cellar/py/3.1/Frameworks/P.framework/Versions/Current": "3.1"])
        XCTAssertEqual(KegLibraries.pathInKeg("\(base)/opt/simdjson/lib/libsimdjson.36.dylib", brewPrefix: base), "lib/libsimdjson.36.dylib")
        XCTAssertEqual(KegLibraries.pathInKeg("\(base)/opt/py/Frameworks/P.framework/Versions/Current/P", brewPrefix: base), "Frameworks/P.framework/Versions/3.1/P", "arşivde simgesel klasörün altı yazmaz")
        XCTAssertNil(KegLibraries.pathInKeg("\(base)/Cellar/x/1.2/lib/libx.dylib", brewPrefix: base), "sürüm klasörü yükseltmeyle silinir")

        try FileManager.default.createDirectory(atPath: base + "/s/simdjson/5.6.0/lib", withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: base + "/s/simdjson/5.6.0/lib/libsimdjson.37.dylib"))
        let bottle = base + "/abc--simdjson--5.6.0.arm64_x.bottle.tar.gz"
        _ = await Shell.runAsync("/usr/bin/tar", arguments: ["-czf", bottle, "-C", base + "/s", "simdjson/5.6.0"])
        let files = await KegLibraries.files(inBottle: bottle)
        XCTAssertEqual(files?.contains("lib/libsimdjson.37.dylib"), true); XCTAssertEqual(files?.contains("lib/libsimdjson.36.dylib"), false)
        let absent = await KegLibraries.files(inBottle: base + "/yok.bottle.tar.gz"), source = await KegLibraries.files(inBottle: base + "/kaynak-1.0.tar.gz")
        XCTAssertNil(absent); XCTAssertNil(source, "kaynak arşivi hazır paket değildir")
    }

    func testKegLibraries_ReadTheReceiptAndSkipAliases() throws {
        let base = try brewTree(dirs: ["Cellar/node@22/22.1.0", "Cellar/icu4c@79/79.1", "Cellar/yarim/1.0"], links: ["opt/node@22": "../Cellar/node@22/22.1.0", "opt/icu4c@79": "../Cellar/icu4c@79/79.1", "opt/icu4c": "../Cellar/icu4c@79/79.1"])
        try Data(#"{"source":{"tap":"homebrew/core"},"runtime_dependencies":[{"full_name":"simdjson","version":"5"},{"full_name":"biri/depo/ozel"}]}"#.utf8).write(to: URL(fileURLWithPath: base + "/Cellar/node@22/22.1.0/INSTALL_RECEIPT.json"))
        XCTAssertEqual(KegLibraries.dependencies(of: "node@22", brewPrefix: base), ["simdjson", "ozel"])
        XCTAssertEqual(KegLibraries.dependencies(of: "icu4c@79", brewPrefix: base), [])
        XCTAssertEqual(Set(KegLibraries.installed(brewPrefix: base)), ["node@22", "icu4c@79"], "takma ad ve bağlanmamış paket sayılmaz")
    }

    // MARK: - Homebrew kurulum düzeni

    /// Hayalî bir Homebrew öneki kurar; `bağ → hedef` çiftleri simgesel bağdır.
    private func brewTree(files: [String] = [], dirs: [String] = [], links: [String: String] = [:]) throws -> String {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("brew-\(UUID().uuidString)").path
        addTeardownBlock { try? FileManager.default.removeItem(atPath: base) }
        for dir in dirs + files.map({ ($0 as NSString).deletingLastPathComponent }) + links.keys.map({ ($0 as NSString).deletingLastPathComponent }) {
            try FileManager.default.createDirectory(atPath: "\(base)/\(dir)", withIntermediateDirectories: true)
        }
        for file in files { try Data().write(to: URL(fileURLWithPath: "\(base)/\(file)")) }
        for (link, target) in links { try FileManager.default.createSymbolicLink(atPath: "\(base)/\(link)", withDestinationPath: target) }
        return base
    }

    func testInstalledKeg_ReadsTheOptLink() throws {
        let base = try brewTree(links: ["opt/mariadb": "../Cellar/mariadb/13.0.2_1", "opt/php@8.5": "../Cellar/php/8.5.8"])
        XCTAssertEqual(PathConfig.installedKeg("mariadb", brewPrefix: base), .init(formula: "mariadb", version: "13.0.2_1"))
        XCTAssertEqual(PathConfig.installedKeg("php@8.5", brewPrefix: base), .init(formula: "php", version: "8.5.8"))
        XCTAssertNil(PathConfig.installedKeg("nginx", brewPrefix: base))
        XCTAssertEqual(PathConfig.installedKegs(brewPrefix: base),
                       ["mariadb": .init(formula: "mariadb", version: "13.0.2_1"), "php@8.5": .init(formula: "php", version: "8.5.8")])
        XCTAssertEqual(PathConfig.installedKegs(brewPrefix: base + "/yok"), [:])
    }

    func testTapFormula_NamesOnlyPackagesFromOutsideHomebrew() throws {
        let base = try brewTree(dirs: ["Cellar/httpd/2.4.70", "Cellar/php@8.1/8.1.33", "Cellar/nginx/1.31.8"])
        try #"{"source":{"tap":"homebrew/core"}}"#.write(toFile: "\(base)/Cellar/httpd/2.4.70/INSTALL_RECEIPT.json", atomically: true, encoding: .utf8)
        try #"{"source":{"tap":"shivammathur/php"}}"#.write(toFile: "\(base)/Cellar/php@8.1/8.1.33/INSTALL_RECEIPT.json", atomically: true, encoding: .utf8)
        XCTAssertNil(PathConfig.tapFormula(.init(formula: "httpd", version: "2.4.70"), brewPrefix: base))
        XCTAssertNil(PathConfig.tapFormula(.init(formula: "nginx", version: "1.31.8"), brewPrefix: base), "makbuz yoksa sorulmaz")
        XCTAssertEqual(PathConfig.tapFormula(.init(formula: "php@8.1", version: "8.1.33"), brewPrefix: base), "shivammathur/php/php@8.1")
    }

    /// 13.1.2_1'den önceki düzen.
    func testMariaDBFiles_OldLayout() throws {
        let base = try brewTree(files: ["etc/my.cnf", "var/mysql/aria_log_control"], dirs: ["Cellar/mariadb/13.0.2_1"])
        let f = MariaDBFiles(brewPrefix: base)
        XCTAssertEqual(f.dataDir, "\(base)/var/mysql")
        XCTAssertEqual(f.settingsDir, "\(base)/etc/my.cnf.d")
        XCTAssertEqual(f.ownConfig, ["\(base)/etc/my.cnf"])
        XCTAssertTrue(f.ownsData)
    }

    /// Yükseltilmiş kurulum: `var/mariadb` eski klasöre bağdır, eski my.cnf `shared.cnf` ile okunur.
    /// Bağ ayrı silinmeli; veri klasörü önce giderse bağ kırılır ve betik "zaten yok" der.
    func testMariaDBFiles_UpgradedLayoutKeepsUsingTheOldFolder() throws {
        let base = try brewTree(files: ["etc/my.cnf", "etc/mariadb/my.cnf", "var/mysql/aria_log_control"],
                                links: ["var/mariadb": "mysql", "etc/mariadb/my.cnf.d/shared.cnf": "../../my.cnf"])
        let f = MariaDBFiles(brewPrefix: base)
        XCTAssertEqual(f.dataDir, "\(base)/var/mysql")
        XCTAssertEqual(f.settingsDir, "\(base)/etc/my.cnf.d")
        let plan = ServiceManager.uninstallPlan(forServiceID: "mariadb", brewPrefix: base)
        XCTAssertEqual(plan.dataPaths, ["\(base)/var/mysql"])
        let link = try XCTUnwrap(plan.allPaths.firstIndex(of: "\(base)/var/mariadb"))
        XCTAssertLessThan(link, try XCTUnwrap(plan.allPaths.firstIndex(of: "\(base)/var/mysql")))
    }

    /// Sıfırdan yeni düzen: BRAMPP'ın ayar dosyası sunucunun OKUDUĞU klasöre yazılmalı.
    func testMariaDBFiles_FreshNewLayout() throws {
        let base = try brewTree(files: ["etc/mariadb/my.cnf", "etc/mariadb/my.cnf.d/.keep", "var/mariadb/aria_log_control"])
        let f = MariaDBFiles(brewPrefix: base)
        XCTAssertEqual(f.dataDir, "\(base)/var/mariadb")
        XCTAssertEqual(f.settingsDir, "\(base)/etc/mariadb/my.cnf.d")
        XCTAssertEqual(f.ownConfig, ["\(base)/etc/mariadb"])
        XCTAssertEqual(f.shared, [])
    }

    /// MySQL'in ya da `mariadb@11.8`in verisi MariaDB kaldırılırken SİLİNMEMELİ.
    func testMariaDBUninstall_NeverDeletesAnotherServersDatabases() throws {
        let mysql = try brewTree(files: ["etc/my.cnf", "etc/mariadb/my.cnf", "var/mysql/mysql.ibd", "var/mariadb/aria_log_control"],
                                 dirs: ["Cellar/mysql/9.6.0"])
        let a = ServiceManager.uninstallPlan(forServiceID: "mariadb", brewPrefix: mysql)
        XCTAssertEqual(a.dataPaths, ["\(mysql)/var/mariadb"])
        XCTAssertFalse(a.allPaths.contains("\(mysql)/var/mysql") || a.allPaths.contains("\(mysql)/etc/my.cnf"))
        XCTAssertEqual(Set(a.preservedPaths), ["\(mysql)/var/mysql", "\(mysql)/etc/my.cnf"])

        let sibling = try brewTree(files: ["etc/my.cnf", "var/mysql/aria_log_control"], dirs: ["Cellar/mariadb@11.8/11.8.4"])
        let b = ServiceManager.uninstallPlan(forServiceID: "mariadb", brewPrefix: sibling)
        XCTAssertEqual(b.dataPaths, [], "ortak veri klasörü silinmemeli")
        XCTAssertFalse(b.destroysData)
        XCTAssertTrue(b.preservedPaths.contains("\(sibling)/var/mysql"))
        let script = ServiceManager.uninstallScript(serviceID: "mariadb", serviceName: "MariaDB", brewName: "mariadb", brewPrefix: sibling)
        XCTAssertFalse(script.contains("rm -rf \"\(sibling)/var/mysql\""))
    }

    func testMariaDBFiles_ReadsTheTablesVersionThroughTheRealFolder() throws {
        let base = try brewTree(files: ["var/mysql/aria_log_control"], links: ["var/mariadb": "mysql"])
        XCTAssertNil(MariaDBFiles(brewPrefix: base).tablesVersion)
        try "13.0.2-MariaDB\n".write(toFile: "\(base)/var/mysql/mariadb_upgrade_info", atomically: true, encoding: .utf8)
        XCTAssertEqual(MariaDBFiles(brewPrefix: base).tablesVersion, "13.0.2-MariaDB")
    }

    /// Günlük silinmez: aylar öncesinin hatası, bugünkü başarısızlığın nedeni diye gösterilmemeli.
    func testMariaDBErrors_OnlyThoseWrittenAfterTheRestart() throws {
        let base = try brewTree(files: ["var/mysql/aria_log_control"])
        let log = """
        2026-11-14  7:21:38 38099 [ERROR] Column count of mysql.proc is wrong
        2026-12-23  9:59:59 0 [ERROR] eski
        2026-12-23 10:00:00 0 [Note] InnoDB: Buffer pool
        2026-12-23 10:00:01 0 [ERROR] InnoDB: Unable to lock ./ibdata1
        """
        try log.write(toFile: "\(base)/var/mysql/mac.err", atomically: true, encoding: .utf8)
        let start = try XCTUnwrap(DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 23, hour: 10).date)
        XCTAssertEqual(MariaDBFiles(brewPrefix: base).errors(since: start),
                       ["2026-12-23 10:00:01 0 [ERROR] InnoDB: Unable to lock ./ibdata1"])
    }

    // MARK: - /etc/hosts modeli (HostsFile)

    /// **Her alan adı İKİ loopback alır.** Yalnızca `127.0.0.1` varken macOS'un AAAA
    /// sorgusu dosyadan yanıtlanamaz ve dışarı çıkar: `.local` adlarında mDNS'in 5 sn
    /// zaman aşımı, `/etc/resolver/test` olan makinelerde `.test` için 30 sn'ye kadar.
    func testHostsFile_AddsBothLoopbacks() {
        let base = "##\n# Host Database\n##\n127.0.0.1\tlocalhost\n255.255.255.255\tbroadcasthost\n::1             localhost\n"
        let out = HostsFile.updating(base, adding: ["shop.test"], removing: [])
        XCTAssertTrue(out.hasPrefix(base), "mevcut içerik bayt bayt korunmalı")
        XCTAssertTrue(HostsFile.hasEntry(out, name: "shop.test", address: "127.0.0.1"))
        XCTAssertTrue(HostsFile.hasEntry(out, name: "shop.test", address: "::1"))
        XCTAssertEqual(HostsFile.missingAddresses(out, name: "shop.test"), [])
        XCTAssertEqual(HostsFile.updating(out, adding: ["shop.test"], removing: []), out,
                       "zaten eşlenmiş ad için hiçbir şey değişmemeli — değişiklik yoksa parola da sorulmaz")
        XCTAssertEqual(HostsFile.updating(out, adding: ["Shop.Test"], removing: []), out,
                       "host adları harf duyarsızdır")
    }

    /// Yalnızca IPv4 satırı olan ad EKSİK sayılmalı (AAAA sorgusu dosyadan çıkıp bekler)
    /// ve yazımda yalnızca eksik satır eklenmeli.
    func testHostsFile_IPv4OnlyEntryIsReportedAndCompleted() {
        let legacy = "127.0.0.1\tlocalhost\n127.0.0.1\tblog.local\n"
        XCTAssertEqual(HostsFile.missingAddresses(legacy, name: "blog.local"), ["::1"])
        XCTAssertEqual(HostsFile.updating(legacy, adding: ["blog.local"], removing: []),
                       legacy + "::1\tblog.local\n")
    }

    /// Dosya yeni satırla bitmiyorsa eklenen satır son satırın kuyruğuna yapışırdı:
    /// hem yeni ad çözülmez hem de yapıştığı satır kalıcı olarak bozulur.
    func testHostsFile_NoTrailingNewlineDoesNotGlue() {
        let s = "127.0.0.1\tlocalhost\n255.255.255.255\tbroadcasthost"
        XCTAssertEqual(HostsFile.updating(s, adding: ["a.test"], removing: []),
                       s + "\n127.0.0.1\ta.test\n::1\ta.test\n")
        XCTAssertEqual(HostsFile.updating("", adding: ["a.test"], removing: []),
                       "127.0.0.1\ta.test\n::1\ta.test\n", "boş dosyanın başına boş satır eklenmemeli")
    }

    /// **Ekleme, kontrol ve silme AYNI ölçütü kullanmalı.** Eskiden silme (`sed`) yalnızca
    /// adın satırın son ve tek alanı olduğu satırı siliyordu: çok adlı satırda hiçbir şey
    /// silinmiyor, kontrol ise "var" demeye devam ediyordu.
    func testHostsFile_RemoveHandlesBothLoopbacksAndSharedLines() {
        let s = """
        127.0.0.1\tlocalhost
        127.0.0.1\ta.test
        ::1\ta.test
        127.0.0.1 a.test b.test # elle
        192.168.1.5\ta.test
        # 127.0.0.1 a.test
        ::1\tselfcontrol.example.local

        """
        let out = HostsFile.updating(s, adding: [], removing: ["A.test"])
        XCTAssertEqual(out, """
        127.0.0.1\tlocalhost
        127.0.0.1\tb.test # elle
        192.168.1.5\ta.test
        # 127.0.0.1 a.test
        ::1\tselfcontrol.example.local

        """, """
        yalnızca loopback satırlarından ad düşmeli; başka adı olan satır kalmalı (yorumu \
        dahil), başka IP'ye yazılmış satıra, yoruma ve kullanıcının kendi satırlarına \
        dokunulmamalı
        """)
        XCTAssertEqual(HostsFile.missingAddresses(out, name: "a.test"), HostsFile.loopbacks)
    }

    /// Sistem adları hiçbir yoldan silinemez — `localhost` satırının gitmesi sistem
    /// genelinde localhost çözümlemesini bozar.
    func testHostsFile_NeverRemovesSystemNames() {
        let s = "127.0.0.1\tlocalhost\n::1\tlocalhost\n255.255.255.255\tbroadcasthost\n"
        XCTAssertEqual(HostsFile.updating(s, adding: [], removing: ["localhost", "LOCALHOST", "broadcasthost"]), s)
    }

    /// Ad, alanın TAMAMI olarak eşleşmeli; yorumdaki ad sayılmaz; CRLF satırları okunur.
    func testHostsFile_HasEntryMatchesWholeActiveFieldsOnly() {
        let s = "127.0.0.1\txa.test\n#127.0.0.1 a.test\n127.0.0.1 b.test#a.test\n127.0.0.1\tc.test\r\n"
        XCTAssertFalse(HostsFile.hasEntry(s, name: "a.test", address: "127.0.0.1"))
        XCTAssertTrue(HostsFile.hasEntry(s, name: "b.test", address: "127.0.0.1"))
        XCTAssertTrue(HostsFile.hasEntry(s, name: "c.test", address: "127.0.0.1"))
        XCTAssertFalse(HostsFile.hasEntry(s, name: "c.test", address: "::1"))

        // Tamamı CRLF bir dosya: her satır ayrı okunmalı, ekleme ve silme çalışmalı.
        let crlf = "127.0.0.1\tlocalhost\r\n127.0.0.1\td.test\r\n::1\td.test\r\n# not\r\n"
        XCTAssertEqual(HostsFile.missingAddresses(crlf, name: "d.test"), [])
        XCTAssertEqual(HostsFile.missingAddresses(crlf, name: "localhost"), ["::1"])
        let removed = HostsFile.updating(crlf, adding: [], removing: ["d.test"])
        XCTAssertEqual(removed, "127.0.0.1\tlocalhost\r\n# not\r\n")
        XCTAssertEqual(HostsFile.updating(crlf, adding: ["d.test"], removing: []), crlf)

        // Tek başına CR satır sonu DEĞİLDİR: macOS'un okuyucuları satırı "\n"e kadar okur
        // ve bu dosyayı tek bir yorum satırı görür. Model de öyle görmeli — yoksa ad hiç
        // çözülmezken "var" sayılır ve hiçbir şey yazılmazdı.
        let bareCR = "#\r127.0.0.1 a.test\r::1 a.test\r"
        XCTAssertEqual(HostsFile.missingAddresses(bareCR, name: "a.test"), HostsFile.loopbacks)
        XCTAssertEqual(HostsFile.updating(bareCR, adding: ["a.test"], removing: []),
                       bareCR + "\n127.0.0.1\ta.test\n::1\ta.test\n")
    }

    /// **Kök yetkiyle çalışan betik, kök OLMADAN gerçekten çalıştırılır.** Kabuk betiğini
    /// metin olarak denetlemek tırnak hatasını yakalamaz; burada AYNI betik, uygulamanın
    /// kullandığı AppleScript sarmalayıcısından geçirilip (`admin: false` — parola
    /// sorulmaz) geçici bir dosya üzerinde koşturulur.
    func testHostsReplaceScript_RunsThroughAppleScriptAndGuardsTheFile() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("brampp hosts \(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let target = dir.appendingPathComponent("hosts").path
        let source = dir.appendingPathComponent("new").path

        let old = Data("127.0.0.1\tlocalhost\n".utf8)
        let new = Data(HostsFile.updating("127.0.0.1\tlocalhost\n", adding: ["a.test"], removing: []).utf8)
        XCTAssertTrue(fm.createFile(atPath: target, contents: old))
        XCTAssertTrue(fm.createFile(atPath: source, contents: new))

        func run(_ script: String) -> Shell.Result {
            Shell.run("/usr/bin/osascript", arguments: ["-e", Shell.appleScriptShellCommand(script, admin: false)])
        }
        func leftovers() throws -> [String] {
            try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".hosts.brampp.") }
        }

        // 1) Başarı: içerik tam olarak hesaplanan, izinler 644, geride geçici dosya yok.
        let ok = run(HostsFile.replaceScript(oldHash: HostsFile.sha256(old), newHash: HostsFile.sha256(new),
                                             source: source, path: target))
        XCTAssertTrue(ok.isSuccess, ok.error)
        XCTAssertEqual(fm.contents(atPath: target), new)
        XCTAssertEqual(try fm.attributesOfItem(atPath: target)[.posixPermissions] as? Int, 0o644)
        XCTAssertEqual(try leftovers(), [])

        // 2) Parola beklenirken dosya değişti: eski özet tutmuyor → DOKUNULMAZ.
        let stale = run(HostsFile.replaceScript(oldHash: HostsFile.sha256(old), newHash: HostsFile.sha256(new),
                                                source: source, path: target))
        XCTAssertFalse(stale.isSuccess)
        XCTAssertTrue(stale.error.contains(HostsFile.changedMarker), stale.error)
        XCTAssertEqual(fm.contents(atPath: target), new)

        // 3) Kaynak hesaplanandan farklı (arada değiştirildi) → DOKUNULMAZ, geçici dosya silinir.
        XCTAssertTrue(fm.createFile(atPath: source, contents: Data("0.0.0.0 bank.example\n".utf8)))
        let bad = run(HostsFile.replaceScript(oldHash: HostsFile.sha256(new),
                                              newHash: HostsFile.sha256(Data("hesaplanan\n".utf8)),
                                              source: source, path: target))
        XCTAssertFalse(bad.isSuccess)
        XCTAssertTrue(bad.error.contains(HostsFile.corruptMarker), bad.error)
        XCTAssertEqual(fm.contents(atPath: target), new)
        XCTAssertEqual(try leftovers(), [])
    }

    /// **Her hosts dosyası okunup bayt bayt geri yazılabilmeli.** UTF-8 ile okunduğunda
    /// yorumunda tek bir Latin-1 harfi olan dosya hiç yazılamıyordu — o makinede hiçbir
    /// alan adı oluşturulamazdı. Eski `>>` yolu baytlarla çalıştığı için bu bir gerilemeydi.
    func testHostsFile_NonUTF8AndUTF8CommentsRoundTripByteForByte() throws {
        var latin1 = Data("127.0.0.1\tlocalhost\n# caf".utf8); latin1.append(0xE9); latin1.append(contentsOf: Array("\n".utf8))
        let utf8 = Data("# Türkçe yorum — ünlü ✓\n127.0.0.1\tlocalhost\n".utf8)
        for original in [latin1, utf8] {
            let text = HostsFile.decode(original)
            XCTAssertEqual(HostsFile.encode(text), original, "değiştirilmeden geri yazım bayt bayt aynı olmalı")
            let updated = try XCTUnwrap(HostsFile.encode(HostsFile.updating(text, adding: ["a.test"], removing: [])))
            XCTAssertEqual(updated.prefix(original.count), original, "mevcut baytlar korunmalı")
            XCTAssertEqual(String(decoding: updated.dropFirst(original.count), as: UTF8.self),
                           "127.0.0.1\ta.test\n::1\ta.test\n")
            // Ekle → sil, taze bir ad için özgün dosyayı geri vermeli.
            let back = HostsFile.updating(HostsFile.decode(updated), adding: [], removing: ["a.test"])
            XCTAssertEqual(HostsFile.encode(back), original)
        }
    }

    /// **Plan, parola istemeden ÖNCE verilen karar.** Değişiklik yoksa parola sorulmaz;
    /// okunamayan dosyada hiçbir şey yazılmaz; yazılacaksa özetler doğru baytlara aittir.
    func testHostsFile_PlanDecidesBeforeAskingForAPassword() throws {
        let fm = FileManager.default
        let file = fm.temporaryDirectory.appendingPathComponent("brampp-plan-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: file) }

        // Geçici dizin kullanıcıya ait: dizin denetimi burada kapatılır, aşağıda ayrıca sınanır.
        func plan(_ add: [String], _ rm: [String]) -> HostsFile.Plan {
            HostsFile.plan(path: file, adding: add, removing: rm, requireRootOwnedDir: false)
        }
        XCTAssertEqual(plan(["a.test"], []), .unreadable)

        let complete = Data("127.0.0.1\ta.test\n::1\ta.test\n".utf8)
        XCTAssertTrue(fm.createFile(atPath: file, contents: complete))
        XCTAssertEqual(plan(["A.test"], []), .unchanged)
        XCTAssertEqual(plan([], ["b.test"]), .unchanged)

        // Kullanıcının yazabildiği dizindeki hedef için parola HİÇ sorulmamalı — kök betiği
        // zaten reddederdi. /etc (kök'e ait bağ) ve /private/etc geçer.
        XCTAssertEqual(HostsFile.plan(path: file, adding: ["b.test"], removing: []), .unsafeDir)
        XCTAssertTrue(HostsFile.isRootOwnedPrivateDir("/etc"))
        XCTAssertTrue(HostsFile.isRootOwnedPrivateDir("/private/etc"))
        XCTAssertFalse(HostsFile.isRootOwnedPrivateDir(fm.temporaryDirectory.path))
        XCTAssertFalse(HostsFile.isRootOwnedPrivateDir("/private/tmp"), "herkese yazılabilir")
        // Varsayılan kurulumda gerçek hedef ve dizini geçmeli — yoksa kimse hosts yazamazdı.
        let real = HostsFile.resolvedTarget()
        XCTAssertEqual(real, "/private/etc/hosts", "/private öneki korunmalı")
        XCTAssertTrue(HostsFile.isRootOwnedPrivateDir((real as NSString).deletingLastPathComponent), real)

        // `/tmp` root'a ait bir BAĞ, gerçek dizin herkese yazılabilir `/private/tmp`.
        // Foundation'ın çözümlemesi `/private`ı silip denetimi bağa baktırıyordu.
        let inTmp = "/tmp/brampp-plan-\(UUID().uuidString)"
        XCTAssertTrue(fm.createFile(atPath: inTmp, contents: complete))
        defer { try? fm.removeItem(atPath: inTmp) }
        let tmpTarget = HostsFile.resolvedTarget(inTmp)
        XCTAssertTrue(tmpTarget.hasPrefix("/private/tmp/"), tmpTarget)
        XCTAssertEqual(HostsFile.plan(path: tmpTarget, adding: ["b.test"], removing: []), .unsafeDir)

        // **Tamamlama tek başına yazım gerektirmez** — yoksa eksiği olan her makinede ilgisiz
        // işlemler parola sorardı. Yazım zaten yapılacaksa eksiklerin HEPSİ aynı parolayla gelir.
        func completing(_ add: [String], _ rm: [String], _ also: [String]) -> HostsFile.Plan {
            HostsFile.plan(path: file, adding: add, removing: rm, completing: also, requireRootOwnedDir: false)
        }
        XCTAssertEqual(completing(["a.test"], [], ["c.test", "d.test"]), .unchanged)
        guard case let .write(_, together, _, done) = completing(["b.test"], [], ["A.TEST", "c.test"]) else {
            return XCTFail("yazılacak bir değişiklik bekleniyordu")
        }
        XCTAssertEqual(String(decoding: together, as: UTF8.self),
                       "127.0.0.1\ta.test\n::1\ta.test\n127.0.0.1\tb.test\n::1\tb.test\n127.0.0.1\tc.test\n::1\tc.test\n",
                       "yalnızca EKSİK satırlar eklenmeli")
        XCTAssertEqual(done, ["c.test"], "istenmeden tamamlananlar kullanıcıya söylenir")
        // Çıkarılan ad, çağıranın bayat listesiyle geri gelmemeli.
        guard case let .write(_, gone, _, _) = completing([], ["a.test"], ["a.test"]) else {
            return XCTFail("silme bekleniyordu")
        }
        XCTAssertEqual(String(decoding: gone, as: UTF8.self), "")

        guard case let .write(oldHash, newData, newHash, _) = plan(["b.test"], ["a.test"]) else {
            return XCTFail("yazılacak bir değişiklik bekleniyordu")
        }
        XCTAssertEqual(oldHash, HostsFile.sha256(complete))
        XCTAssertEqual(newHash, HostsFile.sha256(newData))
        XCTAssertEqual(String(decoding: newData, as: UTF8.self), "127.0.0.1\tb.test\n::1\tb.test\n")
    }

    /// **Kullanıcının bilerek ayırdığı satır geri yazılmamalı.** Canlı siteye bakmak için yoruma
    /// alınan ya da sanal makineye yönlendirilen ad, başka bir alan adı eklenirken sessizce
    /// yerel kopyaya dönüyordu. Doğrudan istenen ad ise yine yazılır.
    func testHostsFile_CompletionLeavesHandMadeOverridesAlone() throws {
        let hosts = "127.0.0.1\tlocalhost\n# 127.0.0.1 canli.test\n#::1\tCANLI.test\n10.0.0.7 vm.test www.vm.test\n"
            + "# 2. sunucu notu eksik.test için\nfe80::1%lo0 bag.test\n"
        XCTAssertEqual(HostsFile.setAside(hosts, among: ["canli.test", "VM.test", "eksik.test", "bag.test", "localhost"]),
                       ["canli.test", "vm.test", "bag.test"])

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("brampp-aside-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: file) }
        try hosts.write(toFile: file, atomically: true, encoding: .utf8)
        guard case let .write(_, data, _, done) = HostsFile.plan(path: file, adding: ["yeni.test"], removing: [],
                                                                 completing: ["canli.test", "vm.test", "eksik.test"],
                                                                 requireRootOwnedDir: false) else { return XCTFail("yazım bekleniyordu") }
        XCTAssertEqual(done, ["eksik.test"])
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       hosts + "127.0.0.1\tyeni.test\n::1\tyeni.test\n127.0.0.1\teksik.test\n::1\teksik.test\n")
        XCTAssertTrue(HostsFile.updating(hosts, adding: ["canli.test"], removing: []).hasSuffix("127.0.0.1\tcanli.test\n::1\tcanli.test\n"))
    }

    /// Metinler "birini devre dışı bırakıp yeniden etkinleştirin, hepsinin satırları birlikte yazılır"
    /// diyor; eksik satırın arayüzdeki tek yolu bu olduğundan söz tutulmalı.
    func testTogglingOneDomain_CompletesTheLinesOfAll() throws {
        let enabled = ["a.test", "b.test", "c.test"]
        for start in ["127.0.0.1\tlocalhost\n",                                              // hiçbirinin satırı yok
                      "127.0.0.1\tlocalhost\n127.0.0.1\ta.test\n127.0.0.1\tb.test\n"] {     // yalnızca IPv4
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("hosts-\(UUID().uuidString)").path
            defer { try? FileManager.default.removeItem(atPath: file) }
            try Data(start.utf8).write(to: URL(fileURLWithPath: file))
            for (adding, removing) in [([String](), ["a.test"]), (["a.test"], [])] {
                guard case let .write(_, data, _, _) = HostsFile.plan(path: file, adding: adding, removing: removing,
                                                                      completing: enabled, requireRootOwnedDir: false) else { continue }
                try data.write(to: URL(fileURLWithPath: file))
            }
            XCTAssertEqual(HostsFile.namesMissingAnyAddress(try XCTUnwrap(HostsFile.read(file)).text, names: enabled), [], start)
        }
    }

    /// **Tamamlama listesi, sıra BEKLENDİKTEN sonra okunmalı.** Parola penceresi açıkken kapatılan
    /// ya da silinen alan adının satırları, öncesinde alınmış listeyle geri yazılıyordu.
    /// Kök yetkisi gerektirdiği için uçtan uca koşturulamaz; sıra kaynakta sabitlenir.
    func testHostsWrite_ReadsTheDomainListAfterWaitingForItsTurn() throws {
        let text = try XCTUnwrap(appSourceFiles().first { $0.path.hasSuffix("/DomainManager.swift") }?.text)
        let body = text[try XCTUnwrap(text.range(of: "private func applyHosts(")).upperBound...]
        let turn = try XCTUnwrap(body.range(of: "hostsWriteInProgress = true"))
        let list = try XCTUnwrap(body.range(of: "let completing = enabledHostNames"))
        let loop = try XCTUnwrap(body.range(of: "for attempt in 1...attempts"))
        XCTAssertTrue(turn.upperBound < loop.lowerBound && loop.upperBound < list.lowerBound)
        // Liste yazıma da VERİLMELİ: verilmese derlenir, ama "hepsinin satırları birlikte yazılır" sözü bozulurdu.
        XCTAssertTrue(body[list.upperBound...].prefix(400).contains("completing: completing)"))
    }

    /// **Büyük hosts dosyası arayüzü kilitlememeli.** Reklam engelleyici listeleri 100 binlerce
    /// satırdır. Eskiden her ad × her adres için dosyanın tamamı yeniden bölünüyordu:
    /// 150 bin satır ve 20 alan adında 8 saniye (Release). Dosya artık bir kez ayrıştırılıyor.
    func testHostsFile_LargeAdBlockFileIsParsedOnce() {
        var lines = ["127.0.0.1\tlocalhost", "::1\tlocalhost"]
        lines.reserveCapacity(150_010)
        for i in 0..<150_000 { lines.append("0.0.0.0 ads\(i).tracker.example") }
        let names = (0..<20).map { "site\($0).test" }
        for n in names { lines.append("127.0.0.1\t\(n)") }
        let content = lines.joined(separator: "\n") + "\n"

        let start = Date()
        XCTAssertEqual(HostsFile.namesMissingAnyAddress(content, names: names).count, 20)
        let out = HostsFile.updating(content, adding: names, removing: [])
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertTrue(out.hasPrefix(content))
        XCTAssertEqual(HostsFile.namesMissingAnyAddress(out, names: names), [])
        // Hata ayıklama derlemesinde bile rahat sığmalı; eski yol bunun katlarıydı.
        XCTAssertLessThan(elapsed, 5, "150 bin satır + 20 ad \(elapsed) sn sürdü")
    }

    /// **Dizin denetimi, kök yetkisiyle HİÇBİR şeye dokunmadan önce.** Hedef dizin root'a ait
    /// değilse geçici dosyaya yol adıyla dokunmak, aynı kullanıcıyla çalışan bir sürecin
    /// root yazımını başka bir dosyaya yönlendirmesine izin verirdi. Denetim yalnızca root
    /// olarak çalışırken anlamlı (testte atlanır), o yüzden sırası metinde sabitlenir.
    func testHostsReplaceScript_ChecksTheDirectoryBeforeCreatingAnything() {
        let script = HostsFile.replaceScript(oldHash: "a", newHash: "b", source: "/tmp/src")
        guard let guardAt = script.range(of: HostsFile.unsafeDirMarker)?.lowerBound,
              let mktempAt = script.range(of: "mktemp")?.lowerBound,
              let catAt = script.range(of: "/bin/cat")?.lowerBound else {
            return XCTFail("betikte dizin denetimi, mktemp ya da cat yok")
        }
        XCTAssertLessThan(guardAt, mktempAt)
        XCTAssertLessThan(guardAt, catAt)
        XCTAssertTrue(script.contains("-user 0 ! -perm +022"),
                      "dizin root'a ait ve grup/diğerlerine yazılamaz olmalı")
    }

    /// **MCP gerçek sebebi söylemeli.** Eskiden her başarısızlık "yönetici izni verilmemiş
    /// olabilir" diye raporlanıyordu; ajan kullanıcıya parolayı yeniden girmesini
    /// söylüyordu — ayrılmış bir ad ya da bozuk bir vhost için bile.
    func testMCPCreateDomainFailure_OnlyBlamesThePasswordForTheHostsStep() {
        let all: [AddDomainFailure] = [.brewMissing, .invalidName, .reservedName, .duplicateName,
                                       .invalidDocumentRoot, .noFreePort, .hostsNotWritten,
                                       .siteFolder, .vhost]
        for f in all {
            let msg = MCPServer.createDomainFailureMessage(f, name: "a.test")
            XCTAssertTrue(msg.contains("a.test"), "\(f): ad mesajda yok")
            XCTAssertEqual(msg.contains("yönetici izni"), f == .hostsNotWritten,
                           "\(f): yönetici izni yalnızca hosts adımında suçlanmalı — \(msg)")
        }
        XCTAssertTrue(MCPServer.createDomainFailureMessage(.hostsNotWritten, name: "a.test")
                        .contains("Hiçbir dosya veya kayıt oluşturulmadı"))
    }

    /// **Teşhis, eksik satırı ADIYLA söylemeli.** Eskiden "dosya okunuyor" demekle yetiniyordu:
    /// satırı silinmiş bir site "sunucu bulunamadı" verirken panel her şey yolunda diyordu.
    func testDiagnostics_HostsFindingNamesTheMissingDomains() {
        let ok = Diagnostics.hostsFinding(missing: [], checked: 3)
        XCTAssertEqual(ok.level, .pass)
        XCTAssertTrue(ok.detail.contains("3"), ok.detail)

        let warn = Diagnostics.hostsFinding(missing: ["b.test", "a.test"], checked: 5)
        XCTAssertEqual(warn.level, .warn)
        XCTAssertTrue(warn.detail.contains("a.test, b.test"), warn.detail)
        XCTAssertTrue(warn.remedy?.contains("yeniden etkinleştirin") == true, "ne yapılacağı söylenmeli")

        // Elle ayrılmış ad eksik sayılmaz: tamamlama ona dokunmaz, uyarı da hiç kapanmazdı.
        let aside = Diagnostics.hostsFinding(missing: [], checked: 3, setAside: ["vm.test"])
        XCTAssertEqual(aside.level, .pass)
        XCTAssertTrue(aside.detail.contains("2/3") && aside.detail.contains("vm.test"), aside.detail)

        let many = Diagnostics.hostsFinding(missing: (1...9).map { "s\($0).test" }, checked: 9)
        XCTAssertTrue(many.detail.contains("(+3)"), many.detail)

        XCTAssertEqual(Diagnostics.hostsFinding(missing: nil, checked: 0).level, .fail)
        // Hiç ad denetlenmediyse "hepsi kayıtlı" DENMEMELİ — denetlenmemiş bir şey doğrulanmış
        // gibi görünürdü (domains.json okunamadığında da buraya düşülür).
        XCTAssertFalse(Diagnostics.hostsFinding(missing: [], checked: 0).detail.contains("hepsi"))
    }

    /// **MCP "etkinleştirildi" derken hosts hatasını gizlememeli.** İstemci bu yanıtı "site
    /// açılıyor" diye okur; satır yazılamadıysa ad hiç çözülmez.
    func testMCPToggleMessage_SaysWhenTheHostsEntryIsMissing() {
        let ok = MCPServer.domainToggledMessage(name: "a.test", enabled: true, hostsOK: true)
        XCTAssertFalse(ok.contains("hosts"), ok)
        let bad = MCPServer.domainToggledMessage(name: "a.test", enabled: true, hostsOK: false)
        XCTAssertTrue(bad.contains("etkinleştirildi") && bad.contains("/etc/hosts"), bad)
        XCTAssertTrue(bad.contains("açılmaz"), "sonucu da söylemeli: \(bad)")
        let off = MCPServer.domainToggledMessage(name: "a.test", enabled: false, hostsOK: false)
        XCTAssertTrue(off.contains("sunulmuyor"), "kapatma BAŞARILI — satır kalması onu geçersiz kılmaz: \(off)")
        // Aynı çağrıyı tekrarlamak eksik satırı yeniden dener; "kapatıp açın" demek vhost'u sildirirdi
        XCTAssertTrue(bad.contains("tekrarlayın") && !bad.contains("devre dışı"), bad)
        XCTAssertEqual(MCPServer.domainToggledMessage(name: "a.test", enabled: true, hostsOK: true, already: true), "'a.test' zaten etkin")
    }

    /// **Geri yükleme ve içe aktarma hosts satırlarını KENDİSİ yazmalı.**
    ///
    /// İkisi de kayıtları toplu getirir ama hosts'a dokunmaz. Bu iş eskiden ayrı bir onarım
    /// şeridine kalıyordu; şerit kaldırıldığında bağlantı unutulsa yeni bir Mac'te geri
    /// yüklenen sitelerin TAMAMI açılmazdı ve hiçbir şey sebebini söylemezdi.
    /// Kök yetkisi gerektirdiği için uçtan uca koşturulamaz; bağlantı kaynakta sabitlenir.
    func testRestoreAndImport_WriteHostsEntriesForTheDomainsTheyBring() throws {
        let files = try appSourceFiles()
        func code(_ name: String) throws -> String {
            // "/" ŞART: "SettingsView.swift" sonekini BrewUpdatesSettingsView.swift da taşır.
            let text = try XCTUnwrap(files.first { $0.path.hasSuffix("/" + name) }?.text, name)
            return text.components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
        }
        let sheet = try code("ContentView.swift")
        XCTAssertTrue(sheet.contains("manager.importDomains { applyRecords() }"),
                      "içe aktarma, kayıtları uygulayan ortak yoldan geçmiyor")
        let restore = try XCTUnwrap(sheet.range(of: "private func performRestore"))
        XCTAssertTrue(sheet[restore.upperBound...].prefix(400).contains("applyRecords("),
                      "geri yükleme, kayıtları uygulayan ortak yoldan geçmiyor")
        let settings = try code("SettingsView.swift")
        let hook = try XCTUnwrap(settings.range(of: "onImport: {"))
        let body = settings[hook.upperBound...].prefix(300)
        let load  = try XCTUnwrap(body.range(of: "loadDomains()"))
        let write = try XCTUnwrap(body.range(of: "writeHostsForEnabledDomains()"),
                                  "gelen alan adlarının hosts satırları yazılmıyor")
        XCTAssertLessThan(load.lowerBound, write.lowerBound,
                          "satırlar, GELEN liste yüklendikten sonra yazılmalı")
    }

    /// CryptoKit özeti, betiğin `shasum -a 256` ile hesapladığıyla AYNI biçimde olmalı —
    /// küçük harf onaltılık, 64 karakter. Aksi halde her yazım "değişti" diye reddedilirdi.
    func testHostsFile_HashMatchesShasum() throws {
        let data = Data("127.0.0.1\tlocalhost\n::1\tlocalhost\n".utf8)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("brampp-hash-\(UUID().uuidString)").path
        XCTAssertTrue(FileManager.default.createFile(atPath: file, contents: data))
        defer { try? FileManager.default.removeItem(atPath: file) }
        let r = Shell.run("/bin/sh", arguments: ["-c", "/usr/bin/shasum -a 256 < \(Shell.quote(file)) | /usr/bin/cut -d' ' -f1"])
        XCTAssertEqual(r.output, HostsFile.sha256(data))
    }

    // MARK: - ps çıktısı ayrıştırma

    /// BOŞLUKLU YOL. Yürütücü "/Users/x/My Tools/node" ise boşluğa göre bölmek
    /// sütunları kaydırır ve kullanıcı komut adının parçasını CPU değeri olarak görür.
    func testParseProcessLine_KeepsColumnsAlignedWithSpacedPath() {
        let p = NativeProcessManager.parseProcessLine("12345 0.4 45678 /Users/x/My Tools/node")
        XCTAssertEqual(p.pid, 12345)
        XCTAssertEqual(p.cpu, "0.4")
        XCTAssertEqual(p.rssKB, 45678)
        XCTAssertEqual(p.command, "node", "yolun son bileşeni alınmalı, sütun kaymamalı")
    }

    func testParseProcessLine_HandlesPlainPathAndEmptyOutput() {
        let p = NativeProcessManager.parseProcessLine("  999 12.5 1024 /opt/homebrew/bin/python3  ")
        XCTAssertEqual(p.pid, 999)
        XCTAssertEqual(p.command, "python3")
        let empty = NativeProcessManager.parseProcessLine("")
        XCTAssertNil(empty.pid); XCTAssertNil(empty.command)
    }

    /// Komut alanı hiç yoksa çökmemeli — ps beklenmedik biçimde kısa dönebilir.
    func testParseProcessLine_ToleratesMissingCommand() {
        let p = NativeProcessManager.parseProcessLine("42 0.0 100")
        XCTAssertEqual(p.pid, 42)
        XCTAssertEqual(p.rssKB, 100)
        XCTAssertNil(p.command)
    }

    // MARK: - PHP alt sistemi

    /// Xdebug'ın RESMÎ yönergesi mutlak yol verir. Yol karşılaştırıldığı için satır
    /// hiç temizlenmiyor, uzantı devre dışı bırakıldıktan sonra bile yükleniyordu.
    func testMainIniExtensions_ResolvesAbsolutePathsAndQuotes() {
        let names = PHPExtensionManager.mainIniExtensionNames(in: """
        extension=redis
        extension="soap.so"
        zend_extension=/opt/homebrew/lib/php/pecl/20230831/xdebug.so
        ; extension=disabled_one
        extension_dir = "/opt/homebrew/lib/php/pecl"
        """)
        XCTAssertEqual(names, ["redis", "soap", "xdebug"],
                       "yorumlanmış satır ve extension_dir sayılmamalı")
    }

    /// `isAlwaysOn` YALNIZCA BRAMPP bloğuna bakmalı: kullanıcının dosyanın başka
    /// yerindeki kendi satırı, bloğun üstünde olduğu için önce görülüp paneli
    /// kilitliyordu.
    func testProfilerAlwaysOn_ReadsOnlyInsideTheManagedBlock() {
        let ini = """
        xdebug.start_with_request = yes
        \(PHPProfiler.beginMark)
        xdebug.mode = profile
        xdebug.start_with_request = trigger
        \(PHPProfiler.endMark)
        """
        XCTAssertFalse(PHPProfiler.isAlwaysOn(in: ini),
                       "blok DIŞINDAKİ kullanıcı satırı okunmamalı")
    }

    func testProfilerAlwaysOn_TrueWhenTheManagedBlockSaysYes() {
        let ini = """
        \(PHPProfiler.beginMark)
        xdebug.mode = profile
        xdebug.start_with_request = yes
        \(PHPProfiler.endMark)
        """
        XCTAssertTrue(PHPProfiler.isAlwaysOn(in: ini))
    }

    // MARK: - Kaldırma betiği güvenliği

    /// Silme başarısızlığı YUTULMAMALI. Eski `rm -rf "yol" && echo "Silindi"` kalıbında
    /// `&&` yüzünden başarısız silme sessizce geçiliyor, betik yine "başarıyla
    /// kaldırıldı" diyordu — MariaDB'de bu, veri dizini DURURKEN kullanıcının
    /// silindiğini sanması demekti.
    func testUninstallScript_ReportsDeletionFailures() {
        let s = ServiceManager.uninstallScript(serviceID: "mariadb", serviceName: "MariaDB",
                                               brewName: "mariadb", brewPrefix: "/opt/homebrew",
                                               port: 3306)
        XCTAssertTrue(s.contains("CLEANUP_FAILED=1"), "başarısız silme bayraklanmalı")
        XCTAssertTrue(s.contains("SİLİNEMEDİ"), "başarısızlık kullanıcıya söylenmeli")
        XCTAssertFalse(s.contains("rm -rf \"/opt/homebrew/var/mysql\" && echo"),
                       "eski yutan kalıp kalmamalı")
    }

    /// Veri dizini, sunucunun durduğu DOĞRULANMADAN silinmemeli: çalışan bir sunucunun
    /// altından dosya çekmek geriye tutarsız bir veri dizini bırakır.
    func testUninstallScript_VerifiesTheServerStoppedBeforeDeleting() {
        let s = ServiceManager.uninstallScript(serviceID: "mariadb", serviceName: "MariaDB",
                                               brewName: "mariadb", brewPrefix: "/opt/homebrew",
                                               port: 3306)
        XCTAssertTrue(s.contains("nc -z 127.0.0.1 3306"), "port gerçekten yoklanmalı")
        let stopIdx = s.range(of: "nc -z 127.0.0.1 3306")?.lowerBound
        let rmIdx   = s.range(of: "CLEANUP_FAILED=0")?.lowerBound
        XCTAssertNotNil(stopIdx); XCTAssertNotNil(rmIdx)
        XCTAssertTrue(stopIdx! < rmIdx!, "doğrulama silmeden ÖNCE gelmeli")
    }

    /// Portu olmayan servis için doğrulama bloğu eklenmemeli — sonsuza dek bekleyen
    /// bir döngü, kaldırmayı hiç bitirmezdi.
    func testUninstallScript_SkipsThePortGuardWhenThereIsNoPort() {
        let s = ServiceManager.uninstallScript(serviceID: "mkcert", serviceName: "mkcert",
                                               brewName: "mkcert", brewPrefix: "/opt/homebrew")
        XCTAssertFalse(s.contains("nc -z 127.0.0.1"))
    }

    // MARK: - Sihirbaz denetimleri

    /// YORUMLANMIŞ include Apache tarafından yok sayılır. Düz alt dize araması onu da
    /// eşleştiriyor, sihirbaz adımı "tamam" gösteriyor ve kullanıcı phpMyAdmin'in
    /// çalışmadığı bir yapılandırmayla kalıyordu.
    func testPhpMyAdminInclude_IgnoresCommentedLines() {
        let line = "IncludeOptional /opt/homebrew/etc/httpd/extra/phpmyadmin.conf"
        XCTAssertFalse(SetupWizardView.httpdIncludesPhpMyAdmin("# \(line)\n", includeLine: line),
                       "yorumlanmış include etkin sayılmamalı")
        XCTAssertFalse(SetupWizardView.httpdIncludesPhpMyAdmin("   #\(line)\n", includeLine: line))
        XCTAssertTrue(SetupWizardView.httpdIncludesPhpMyAdmin("\(line)\n", includeLine: line))
        XCTAssertTrue(SetupWizardView.httpdIncludesPhpMyAdmin("  \(line)  \n", includeLine: line))
        XCTAssertFalse(SetupWizardView.httpdIncludesPhpMyAdmin("", includeLine: line))
    }

    // MARK: - PHP-FPM havuz normalleştirmesi

    /// ÇOK HAVUZLU www.conf. Her `listen` satırı aynı değere çevrilirse iki havuz aynı
    /// porta bağlanmaya çalışır ve php-fpm "Address already in use" ile HİÇ başlamaz.
    func testFPMNormalize_TouchesOnlyTheFirstPool() {
        let out = PHPFPMConfigManager.normalized("""
        [www]
        listen = /tmp/eski.sock
        user = nobody
        [site2]
        listen = 127.0.0.1:9999
        user = someone
        """, version: "8.3")
        XCTAssertTrue(out.contains("[site2]\nlisten = 127.0.0.1:9999"),
                      "ikinci havuz OLDUĞU GİBİ kalmalı")
        XCTAssertTrue(out.contains("user = someone"), "ikinci havuzun user'ı korunmalı")
        XCTAssertEqual(out.components(separatedBy: "listen = 127.0.0.1:9999").count - 1, 1)
    }

    /// Eksik direktifler BÖLÜMÜN sonuna girmeli; dosyanın sonuna eklenen bir `listen`
    /// bir SONRAKİ havuza ait olurdu.
    func testFPMNormalize_AddsMissingDirectivesInsideTheFirstPool() {
        let out = PHPFPMConfigManager.normalized("[www]\nphp_admin_value[x] = 1\n[other]\nlisten = /tmp/o.sock",
                                                 version: "8.3")
        let wwwIdx   = out.range(of: "[www]")!.lowerBound
        let otherIdx = out.range(of: "[other]")!.lowerBound
        let userIdx  = out.range(of: "user = _www")!.lowerBound
        XCTAssertTrue(wwwIdx < userIdx && userIdx < otherIdx,
                      "eksik direktif ilk havuzun İÇİNE girmeli")
    }

    /// `listen` ile `listen.owner` karışmamalı — önek eşleşmesi ikisini birbirine yazardı.
    func testFPMNormalize_DoesNotConfuseListenWithListenOwner() {
        let out = PHPFPMConfigManager.normalized("[www]\nlisten.owner = nobody\nlisten = /tmp/s.sock",
                                                 version: "8.3")
        XCTAssertTrue(out.contains("listen.owner = _www"))
        XCTAssertTrue(out.contains("listen = 127.0.0.1:"))
        XCTAssertFalse(out.contains("/tmp/s.sock"))
    }

    /// Bağlı kalan bir disk kalıbı, her açılışta "volume is read only" hatası
    /// ürettiriyordu: temizlik onu silmeye çalışıyor, silemiyor. Uygulama ayırmayı
    /// yapamadan çıkarsa betik kurtarmalı — o, çıkıştan SONRA çalışan tek şey.
    func testSelfUpdater_SwapScriptDetachesLeftoverImages() {
        let s = SelfUpdater.swapScript(parentPID: 1, stagedPath: "/A/.new",
                                       targetPath: "/A/BRAMPP.app",
                                       logPath: "/A/log", binaryName: "BRAMPP")
        XCTAssertTrue(s.contains("hdiutil detach"), "betik bağlı kalmış kalıbı ayırmalı")
        // Ayırma, uygulamayı AÇMADAN önce olmalı: yeni sürüm açılıp temizliği
        // çalıştırırsa aynı hatayı yine görürüz.
        let detachIdx = s.range(of: "hdiutil detach")?.lowerBound
        let openIdx   = s.range(of: "open '/A/BRAMPP.app'")?.lowerBound
        XCTAssertNotNil(detachIdx); XCTAssertNotNil(openIdx)
        XCTAssertTrue(detachIdx! < openIdx!, "ayırma açmadan ÖNCE gelmeli")
    }

    // MARK: - Apache/Nginx port çakışması

    /// Homebrew'un stok httpd-ssl.conf'u `Listen 8443` ile gelir ve BRAMPP'ın şemasında
    /// 8443 NGINX'indir. Olduğu gibi korunursa iki servis aynı porta bağlanmaya çalışır;
    /// ikinci başlayan düşer. Yazılacak port bu durumda 443 olmalı.
    func testApacheHTTPSForWrite_AvoidsNginxPort() {
        XCTAssertEqual(WebServerPorts.resolveApacheHTTPSForWrite(current: 8443, nginxHTTPS: 8443), 443,
                       "nginx'in portuyla çakışan değer 443'e dönmeli")
    }

    /// Kullanıcının BİLEREK seçtiği port korunmalı — çakışma yoksa dokunulmaz.
    func testApacheHTTPSForWrite_KeepsADeliberateChoice() {
        XCTAssertEqual(WebServerPorts.resolveApacheHTTPSForWrite(current: 9443, nginxHTTPS: 8443), 9443)
        XCTAssertEqual(WebServerPorts.resolveApacheHTTPSForWrite(current: 443,  nginxHTTPS: 8443), 443)
        // Nginx de taşınmış olabilir: çakışma nginx'in GERÇEK portuna göre ölçülür.
        XCTAssertEqual(WebServerPorts.resolveApacheHTTPSForWrite(current: 9443, nginxHTTPS: 9443), 443)
    }

    /// **Paylaşım kapatma denemesinin sonucu HİÇBİR çağrı yerinde atılamaz.**
    ///
    /// `stopShareBeforeVHostChange` yalnızca cloudflared SIGKILL'den sağ çıktığında `false`
    /// döner — yani herkese açık adres HÂLÂ YAYINDA. Üstüne vhost silinirse o adres
    /// varsayılan siteyi, yani localhost kökünü sunmaya başlar.
    ///
    /// Üç çağıran var ve koruma uzun süre yalnızca birinde vardı. Bu test dördüncüsü
    /// eklendiğinde aynı sessiz açığın tekrarlanmasını engeller.
    func testShareStop_ResultIsNeverDiscarded() throws {
        let files = try appSourceFiles()
        var checked = 0

        for (path, text) in files {
            let lines = text.components(separatedBy: .newlines)
            for (i, line) in lines.enumerated() where line.contains("stopShareBeforeVHostChange(") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("///") || t.hasPrefix("//") { continue }
                if t.contains("func stopShareBeforeVHostChange") { continue }   // tanım
                checked += 1
                // `guard` aynı satırda ya da hemen üstünde olabilir (satır kaydırma).
                let context = (i > 0 ? lines[i - 1] : "") + " " + line
                XCTAssertTrue(context.contains("guard"), """
                              \(path):\(i + 1) — paylaşım kapatmanın sonucu atılıyor. \
                              `false` demek tünelin HÂLÂ AYAKTA olduğu demek; vhost'u yine de \
                              silmek herkese açık adresi varsayılan siteye düşürür. \
                              `guard await stopShareBeforeVHostChange(...) else { … }` kullanın.
                              """)
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 3,
                                    "Üç çağrı yeri bekleniyordu, \(checked) bulundu — "
                                  + "yeniden adlandırıldıysa test güncellensin")
    }

    /// **Devre dışı bırakma, vhost gerçekten silinmeden "kapalı" diyemez.**
    ///
    /// Silme sonucu atılıyordu: vhost kaldırılamadığında site YAYINDA kalıyor ama kayıt
    /// "devre dışı" yazılıp arayüz kapalı gösteriyordu. Bir alan adını kapatan kullanıcının
    /// niyeti "artık sunulmasın"dır; kapanmadığını söylememek en kötü sessizlik.
    ///
    /// Sıra bilerek `addDomain`in TERSİ ve test bunu da sabitler: kayıt yıkımdan SONRA
    /// yazılır. Ters çevirmek "kayıt kapalı ama site yayında" durumunu üretirdi.
    /// Yönetici parolası dakikalarca beklenebilir. O süre boyunca açılan site yüklenmemiş, kapatılan site yayında kalmasın.
    func testSetDomainEnabled_AsksForThePasswordLast() throws {
        let text = try XCTUnwrap(appSourceFiles().first { $0.path.hasSuffix("/DomainManager.swift") }?.text)
        let rest = text[try XCTUnwrap(text.range(of: "func setDomainEnabled")).upperBound...]
        let parts = String(rest[..<(try XCTUnwrap(rest.range(of: "\n    }\n")).lowerBound)]).components(separatedBy: "log.dom.disabling")
        for (branch, hosts) in [(parts[0], "addToHosts("), (parts[1], "removeFromHosts(")] {
            let order = try ["saveDomains()", "reloadWebServer(for:", hosts].map { try XCTUnwrap(branch.range(of: $0), $0).lowerBound }
            XCTAssertEqual(order, order.sorted(), hosts)
        }
    }

    /// İptal edilen bir oturum kapatmadan sonra Dock'taki "Kapat" yine yalnızca gizlemeli.
    func testPowerOff_AnnouncementExpires() {
        let t = Date()
        XCTAssertFalse(BRAMPPAppDelegate.isPoweringOff(since: nil, now: t))
        XCTAssertTrue(BRAMPPAppDelegate.isPoweringOff(since: t, now: t.addingTimeInterval(119)))
        for late in [120.0, -5] { XCTAssertFalse(BRAMPPAppDelegate.isPoweringOff(since: t, now: t.addingTimeInterval(late))) }
    }

    /// Menü çubuğu etikette tek görsel çizer: raf, servis sayısı ve yayın dalgaları aynı şablonda, bu sırayla durmalı.
    func testMenuBarIcon_ShowsEveryPart() throws {
        for running in [0, 4, 12] {
            let icon = MenuBarIcon.sharing(running: running), w = Int(icon.size.width)
            XCTAssertTrue(icon.isTemplate); XCTAssertEqual(icon.size.height, 18)
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: 18, bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            icon.draw(in: NSRect(x: 0, y: 0, width: w, height: 18)); NSGraphicsContext.restoreGraphicsState()
            func ink(_ columns: Range<Int>) -> Int { columns.reduce(0) { n, x in n + (0..<18).filter { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.3 }.count } }
            XCTAssertGreaterThan(ink(0..<18), 20, "raf"); XCTAssertGreaterThan(ink((w - 14)..<w), 20, "dalgalar")
            if running > 0 { XCTAssertGreaterThan(ink(21..<28), 5, "sayı") }
        }
        XCTAssertGreaterThan(MenuBarIcon.sharing(running: 12).size.width, MenuBarIcon.sharing(running: 4).size.width)
    }

    func testDisableDomain_DoesNotClaimOffUntilTheVHostIsGone() throws {
        let files = try appSourceFiles()
        guard let (_, text) = files.first(where: { $0.path.hasSuffix("DomainManager.swift") }) else {
            throw XCTSkip("DomainManager.swift okunamadı")
        }
        guard let start = text.range(of: "func setDomainEnabled") else {
            throw XCTSkip("setDomainEnabled bulunamadı")
        }
        let rest = String(text[start.upperBound...])
        let whole = rest.range(of: "\n    }\n").map { String(rest[..<$0.lowerBound]) } ?? rest

        // YALNIZCA devre dışı bırakma dalı. Fonksiyonun tamamına bakmak yanıltır:
        // etkinleştirme dalı önce gelir ve kendi `saveDomains()`ini taşır, dolayısıyla
        // "kayıt silmeden sonra mı yazılıyor" sorusu yanlış eşleşmeyle hep hayır çıkardı.
        guard let disableAt = whole.range(of: "log.dom.disabling")?.lowerBound else {
            throw XCTSkip("devre dışı bırakma dalı bulunamadı — test güncellensin")
        }
        let body = String(whole[disableAt...])

        // Silme sonucu bir yere bağlanmalı — çıplak çağrı sonucu atar.
        XCTAssertFalse(body.contains("\n            FileHelper.remove(domain.vhostConfigPath)\n"),
                       "vhost silme sonucu atılıyor — silinemezse site yayında kalır "
                     + "ama kayıt 'devre dışı' yazılır")
        XCTAssertTrue(body.contains("teardownOK"),
                      "yıkımın başarısı izlenmiyor")

        // Kayıt, yıkımdan SONRA yazılmalı (addDomain'in tersi — gerekçesi kodda).
        guard let removeAt = body.range(of: "FileHelper.remove(domain.vhostConfigPath)")?.lowerBound,
              let saveAt = body.range(of: "saveDomains()")?.lowerBound else {
            return XCTFail("beklenen çağrılar bulunamadı — test güncellensin")
        }
        XCTAssertLessThan(removeAt, saveAt,
                          "devre dışı bırakmada kayıt yıkımdan SONRA yazılmalı: tersi, "
                        + "kullanıcının kapalı sandığı bir sitenin yayında kalması demek")
    }

    // MARK: - Geri yükleme temizleyicisi

    /// **Geri yükleme, silmeden önce canlı bir şey olup olmadığına danışmalı.**
    ///
    /// `removeDomain` açık paylaşım kapatılamadıysa vhost'u silmeyi reddediyor; geri
    /// yükleme yolu aynı işi hiçbir denetim olmadan yapıyordu. Tünel ayakta kalır,
    /// `Host` başlığını artık var olmayan bir server bloğuna taşır ve istek VARSAYILAN
    /// siteye düşer — localhost kökü, phpMyAdmin ve Adminer dâhil.
    ///
    /// Ayrıca `localhost` hiçbir zaman `domains.json`da değildir ama vhost'u BRAMPP'ın
    /// yazdığı varsayılan sitedir; önek denetimi yalnızca `000-localhost` biçimini
    /// yakaladığından düz `localhost.conf` öksüz sayılıp silinebiliyordu.
    func testRestoreReaper_ConsultsLivenessAndProtectsTheDefaultSite() throws {
        let files = try appSourceFiles()
        guard let (_, text) = files.first(where: { $0.path.hasSuffix("BackupRestoreManager.swift") }) else {
            throw XCTSkip("BackupRestoreManager.swift okunamadı")
        }
        guard let start = text.range(of: "func reconcileOrphanConfigs") else {
            throw XCTSkip("reconcileOrphanConfigs bulunamadı")
        }
        let rest = String(text[start.upperBound...])
        let body = rest.range(of: "\n    }\n").map { String(rest[..<$0.lowerBound]) } ?? rest

        // Silme kararı canlılığa danışmadan verilemez.
        guard let liveAt = body.range(of: "liveHolder(for:")?.lowerBound else {
            return XCTFail("reconcileOrphanConfigs canlılığa hiç danışmıyor — "
                         + "açık bir tünelin altından vhost'u çekebilir")
        }
        guard let removeAt = body.range(of: "FileHelper.remove(")?.lowerBound else {
            return XCTFail("silme çağrısı bulunamadı — test güncellensin")
        }
        XCTAssertLessThan(liveAt, removeAt,
                          "canlılık denetimi SİLMEDEN ÖNCE gelmeli")

        // Varsayılan site korunmalı — düz "localhost" biçimi dâhil.
        for stem in ["localhost", "LocalHost", "localhost-ssl", "000-localhost"] {
            XCTAssertTrue(BackupRestoreManager.isSystemManagedConf(stem),
                          "\(stem) sistem dosyası sayılmalı — silinirse eşleşmeyen her "
                        + "istek rastgele bir alan adının vhost'una düşer")
        }
        // Sıradan bir alan adı sistem dosyası DEĞİLDİR; aksi halde temizleyici hiç iş yapmaz.
        XCTAssertFalse(BackupRestoreManager.isSystemManagedConf("shop.test"))
    }

    // MARK: - Alan adı oluşturma sırası

    /// **Kayıt, vhost yazılmadan ÖNCE eklenmeli.**
    ///
    /// İki ayrı gerekçe aynı sırayı dayatıyor ve ikisi de sessizce kırılabilir:
    ///
    /// 1. Kayıt sonda yazılırsa arada makine, BRAMPP'ın hiç bilmediği bir alan adını
    ///    sunmaya hazır hâle gelir — dosyalar var, kayıt yok. (Süresiz bekleyebilen hosts
    ///    adımı bu yüzden HER ŞEYDEN önce: o beklerken diskte bu ada ait hiçbir şey yok.)
    /// 2. `createVHostConfigLocked` yazımdan hemen önce "bu kayıt hâlâ duruyor mu" diye
    ///    bakıyor (silinen alan adının vhost'unun geri yazılmasını engellemek için).
    ///    Kayıt sonda eklenirse OLUŞTURMANIN KENDİ yazımı da iptal edilir.
    ///
    /// İkincisi bu projede gerçekten oldu: koruma eklendi, alan adı oluşturma tamamen
    /// bozuldu ve tek bir test bunu yakalamadı — `addDomain`i uçtan uca koşturan bir test
    /// yok, çünkü canlı Homebrew gerektiriyor. Sıra, kaynak düzeyinde sabitlenir.
    func testAddDomain_SavesTheRecordBeforeWritingTheVHost() throws {
        let files = try appSourceFiles()
        guard let (_, text) = files.first(where: { $0.path.hasSuffix("DomainManager.swift") }) else {
            throw XCTSkip("DomainManager.swift okunamadı")
        }
        guard let start = text.range(of: "func addDomain") else {
            throw XCTSkip("addDomain bulunamadı — yeniden adlandırıldıysa test güncellensin")
        }
        let rest = String(text[start.upperBound...])
        // Gövde: fonksiyonun kendi kapanışına kadar (tür düzeyi girinti). Açıklama
        // satırları atılır — sıralamayı anlatan bir yorum, kodun kendisi sanılmasın.
        let raw = rest.range(of: "\n    }\n").map { String(rest[..<$0.lowerBound]) } ?? rest
        let body = raw.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")

        guard let appendAt = body.range(of: "domains.append(domain)")?.lowerBound else {
            return XCTFail("addDomain kaydı hiç eklemiyor?")
        }
        guard let vhostAt = body.range(of: "createVHostConfig(for: domain)")?.lowerBound else {
            return XCTFail("addDomain vhost yazmıyor?")
        }
        XCTAssertLessThan(appendAt, vhostAt, """
                          addDomain kaydı vhost yazımından SONRA ekliyor. \
                          Bu sırayla createVHostConfigLocked'in varlık denetimi oluşturmanın \
                          kendi yazımını iptal eder ve alan adı oluşturma tamamen bozulur; \
                          ayrıca arada dosyaları olan ama kaydı olmayan bir pencere kalır.
                          """)

        // **Hosts, kayıttan ve dosyalardan ÖNCE.** Kayıt parola penceresinden önce
        // yazıldığında form kendi kaydını görüp "bu ad zaten mevcut" diyordu; hosts en
        // sondayken de parola iptal edilse bile alan adı "oluşturulmuş" sayılıyordu.
        guard let hostsAt = body.range(of: "await addToHosts(domain.name)")?.lowerBound else {
            return XCTFail("addDomain hosts girişini yazmıyor?")
        }
        XCTAssertLessThan(hostsAt, appendAt, """
                          addDomain hosts girişini kayıttan SONRA yazıyor. Kullanıcı hosts                           kaydı olmadan oluşturmayı onaylamadıkça hiçbir şey oluşmamalı.
                          """)
        XCTAssertTrue(body.contains("await ask()") && body.contains("return .hostsNotWritten"),
                      "hosts yazılamadığında karar çağırana (arayüz: atla/iptal) sorulmuyor "
                    + "ya da vazgeçmede gerçek sebep döndürülmüyor")

        // Port, hosts beklemesinden ÖNCE ayrılmalı: o bekleme süresiz ve bu arada ikinci
        // bir oluşturma aynı boş portu alıp iki uygulamayı aynı porta bağlardı.
        guard let reserveAt = body.range(of: "creatingPorts[domainID] = p")?.lowerBound else {
            return XCTFail("oluşturma sırasında port ayrılmıyor")
        }
        XCTAssertLessThan(reserveAt, hostsAt, "port, hosts beklemesinden SONRA ayrılıyor")

        // Yarıda kalan oluşturma kaydı geride bırakmamalı.
        XCTAssertTrue(body.contains("func abandon()"),
                      "başarısızlık yollarında kaydı geri alan bir yol yok — "
                    + "dosyasız bir kayıt kalırdı")
    }

    // MARK: - MCP izin tablosu

    /// Beklenen tablo. **Bu liste ürünün güvenlik sınırıdır** — 127.0.0.1:8765'e
    /// bağlanan bir yapay zekâ istemcisiyle yıkıcı araçlar arasındaki tek engel.
    /// Değiştirmek bilinçli bir karar olmalı, o yüzden burada birebir yazılı.
    private static let expectedMCPTable: [(String, MCPScope, Bool)] = [
        ("list_domains",       .domains,   false),
        ("create_domain",      .domains,   true),
        ("update_domain",      .domains,   true),
        ("set_domain_enabled", .domains,   true),
        ("health_check",       .domains,   false),
        ("start_app",          .domains,   true),
        ("stop_app",           .domains,   true),
        ("app_status",         .domains,   false),
        ("service_status",     .services,  false),
        ("start_service",      .services,  true),
        ("stop_service",       .services,  true),
        ("install_service",    .services,  true),
        ("restart_service",    .services,  true),
        ("db_list",            .databases, false),
        ("db_create",          .databases, true),
        ("db_export",          .databases, true),
        ("db_import",          .databases, true),
        ("db_query",           .databases, false),   // allow_write / allow_destructive ayrı denetlenir
        ("db_tables",          .databases, false),
        ("db_describe",        .databases, false),
        ("read_log",           .logs,      false),
        ("read_domain_log",    .logs,      false),
        ("list_shares",        .sharing,   false),
        ("start_share",        .sharing,   true),
        ("stop_share",         .sharing,   true),
    ]

    /// **Her aracın alanı ve yazma gereksinimi sabitlenir.**
    ///
    /// 23 girdinin `scope`/`needsWrite` çifti elle yazılıyor ve hiçbir seviyede
    /// doğrulaması yoktu. Bir bayrağı ters çevirmek — ya da yeni bir aracı yanlış
    /// alana koymak — yıkıcı bir aracı salt-okunur bir izinde SESSİZCE görünür kılardı;
    /// ne derleyici ne çalışma zamanı bir şey söylerdi.
    func testMCPPermissionTable_MatchesTheDeclaredBoundary() {
        let actual = MCPServer.permissionTable()
        XCTAssertEqual(actual.count, Self.expectedMCPTable.count,
                       "araç sayısı değişti — tablo bilinçli olarak güncellenmeli")

        let actualByName = Dictionary(uniqueKeysWithValues: actual.map { ($0.name, $0) })
        for (name, scope, needsWrite) in Self.expectedMCPTable {
            guard let a = actualByName[name] else {
                XCTFail("\(name) araç listesinden kayboldu"); continue
            }
            XCTAssertEqual(a.scope, scope, "\(name) alanı değişmiş")
            XCTAssertEqual(a.needsWrite, needsWrite, "\(name) yazma gereksinimi değişmiş")
        }
        // Listede olmayan yeni bir araç da sessizce geçmemeli.
        for a in actual where !Self.expectedMCPTable.contains(where: { $0.0 == a.name }) {
            XCTFail("\(a.name) tabloda yok — yeni araç eklendiyse izni bilinçli seçilmeli")
        }
    }

    /// **Geçit, her alan × her düzey için doğru yanıtı vermeli.**
    ///
    /// `tools/list` süzmesiyle `tools/call` denetimi AYNI kararı vermek zorunda; ikisi
    /// ayrışırsa araç listede görünmez ama çağrıldığında çalışır (ya da tersi).
    func testMCPGate_ReadWriteNoneBehaveAsDeclared() {
        for level in [MCPPermission.none, .read, .write] {
            for (name, scope, needsWrite) in Self.expectedMCPTable {
                var s = AppSettings()
                switch scope {
                case .domains:   s.mcpPermDomains   = level.rawValue
                case .services:  s.mcpPermServices  = level.rawValue
                case .databases: s.mcpPermDatabases = level.rawValue
                case .logs:      s.mcpPermLogs      = level.rawValue
                case .sharing:   s.mcpPermSharing   = level.rawValue
                }
                let expected = needsWrite ? (level == .write) : (level != .none)
                XCTAssertEqual(MCPServer.isToolPermitted(name, in: s), expected,
                               "\(name) — \(scope.rawValue) alanı \(level.rawValue) iken "
                             + "\(expected ? "izinli" : "yasak") olmalıydı")
            }
        }
    }

    /// **Bozuk bir izin değeri en kısıtlayıcı düzeye düşer.**
    ///
    /// Ayar dosyası elle düzenlenip geçersiz bir değer yazılırsa erişim AÇILMAMALI.
    func testMCPPermission_UnknownValueClosesTheDoor() {
        for raw in ["", "yes", "READ", "admin", "true"] {
            XCTAssertEqual(MCPPermission.parse(raw), .none, "'\(raw)' kapalıya düşmeli")
        }
        XCTAssertEqual(MCPPermission.parse("read"), .read)
        XCTAssertEqual(MCPPermission.parse("write"), .write)
    }

    /// **Yükselen kullanıcı da paylaşımı kapalı bulmalı — ÇÖZÜMLEME yolundan.**
    ///
    /// Var olan bir kurulumda `settings.json` `mcpPermSharing` alanını içermez, çünkü
    /// alan sonradan eklendi. Varsayılanı yalnızca `AppSettings()` üzerinden sınamak
    /// bu yolu hiç denemez — oysa yükselen HER kullanıcı buradan geçer. Alan eksikken
    /// çözümleme "kapalı" vermezse, tünel açan araçlar sessizce izinli hâle gelirdi.
    func testMCPSharing_DefaultsToNoAccessWhenSettingsPredateTheField() throws {
        let json = """
        {"mcpPermDomains":"write","mcpPermServices":"write",
         "mcpPermDatabases":"read","mcpPermLogs":"read"}
        """
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(MCPPermission.parse(s.mcpPermSharing), MCPPermission.none,
                       "alan yokken paylaşım KAPALI olmalı")
        // Diğer alanların okunduğu da doğrulanır — yoksa test her şeyi nil sanıp geçerdi.
        XCTAssertEqual(MCPPermission.parse(s.mcpPermDomains), .write)
        XCTAssertFalse(MCPServer.isToolPermitted("start_share", in: s))
        XCTAssertFalse(MCPServer.isToolPermitted("list_shares", in: s))
        XCTAssertTrue(MCPServer.isToolPermitted("create_domain", in: s))
    }

    // MARK: - nginx.conf yedekleri

    /// **En eski yedek asla silinmez** — kullanıcının BRAMPP öncesi nginx.conf'u odur.
    ///
    /// `rewriteMainConfig` rutin işlemlerde de koşuyor (Adminer kur-kaldır, varsayılan
    /// PHP değişimi) ve her seferinde bir yedek bırakıyor. Eski budama en eskiden
    /// başlayarak siliyordu: altı işlemden sonra geri dönülecek ASIL dosya gidiyordu ve
    /// geriye yalnızca BRAMPP'ın kendi ürettiği beş sürüm kalıyordu.
    func testNginxBackups_NeverPruneTheOldest() {
        let names = (1...9).map { "nginx.conf.brampp-bak-2026081\($0)-120000" }   // kronolojik
        let prune = NginxConfigManager.backupsToPrune(names, keep: 5)

        XCTAssertFalse(prune.contains(names[0]), "en eski yedek KORUNMALI — \(prune)")
        for kept in names.suffix(5) {
            XCTAssertFalse(prune.contains(kept), "en yeni beş korunmalı: \(kept)")
        }
        // 9 dosya: 1 en eski + 5 en yeni korunur → 3 silinir
        XCTAssertEqual(Set(prune), Set(names[1...3]))

        // Sınır: eşik aşılmadıysa hiçbir şey silinmez
        XCTAssertTrue(NginxConfigManager.backupsToPrune(Array(names.prefix(5)), keep: 5).isEmpty)
        XCTAssertTrue(NginxConfigManager.backupsToPrune([], keep: 5).isEmpty)
        // ALTI dosya: en eski (1) + en yeni beş (5) = altısı da korunur, hiçbiri gitmez.
        // "En eskiyi koru" kuralı, saklanan gerçek sayıyı sessizce keep+1'e çıkarır.
        XCTAssertTrue(NginxConfigManager.backupsToPrune(Array(names.prefix(6)), keep: 5).isEmpty,
                      "altı dosyada budama olmamalı — koruma keep+1 demek")
        // YEDİ dosyada ilk budama: en eskinin hemen ardındaki gider.
        let seven = Array(names.prefix(7))
        XCTAssertEqual(NginxConfigManager.backupsToPrune(seven, keep: 5), [seven[1]])
    }

    // MARK: - Temiz makinede kurulum

    /// **Stok `httpd-ssl.conf`un gösterdiği sertifikalar Homebrew tarafından VERİLMEZ.**
    ///
    /// Bu, uygulamanın tasarlandığı makinede kurulamamasının sebebiydi ve izole bir
    /// yapılandırmayla yeniden üretildi:
    ///
    ///     SSLCertificateFile: file '/opt/homebrew/etc/httpd/server.crt' does not exist
    ///
    /// Zincir: brew dosyayı verir → BRAMPP "dosya var" diye include'ı açar →
    /// `configtest` düşer → yazılanlar geri alınır → Apache grubu tamamlanmaz →
    /// grup zorunlu olduğundan "Tamamla" hiç etkinleşmez.
    ///
    /// Yorumlanmış satırların atlanması testin ikinci yarısı: stok dosya üç
    /// `SSLCertificateFile` satırı taşır ve ikisi örnektir; onları da "gerekli" saymak
    /// BRAMPP'ın KENDİ geçerli dosyasını bile kullanılamaz ilan ederdi.
    func testApacheSSLConf_ReportsOnlyTheCertificatesItActuallyUses() {
        // Homebrew'un stok dosyasının biçimi — iki etkin satır, dördü yorumlu.
        let stock = """
        SSLCertificateFile "/opt/homebrew/etc/httpd/server.crt"
        #SSLCertificateFile "/opt/homebrew/etc/httpd/server-dsa.crt"
        #SSLCertificateFile "/opt/homebrew/etc/httpd/server-ecc.crt"
        SSLCertificateKeyFile "/opt/homebrew/etc/httpd/server.key"
        #SSLCertificateKeyFile "/opt/homebrew/etc/httpd/server-dsa.key"
        """
        XCTAssertEqual(Diagnostics.sslCertificatePaths(in: stock),
                       ["/opt/homebrew/etc/httpd/server.crt",
                        "/opt/homebrew/etc/httpd/server.key"],
                       "yalnızca yorumlanmamış satırlar sayılmalı")

        // BRAMPP'ın kendi yazdığı dosya — mkcert yolları, tırnaklı.
        let ours = """
        <VirtualHost _default_:443>
            SSLEngine on
            SSLCertificateFile "/Users/x/Library/Application Support/BRAMPP/ssl/localhost/cert.pem"
            SSLCertificateKeyFile "/Users/x/Library/Application Support/BRAMPP/ssl/localhost/key.pem"
        </VirtualHost>
        """
        let paths = Diagnostics.sslCertificatePaths(in: ours)
        XCTAssertEqual(paths.count, 2)
        XCTAssertTrue(paths[0].hasSuffix("/ssl/localhost/cert.pem"), "boşluklu yol bölünmemeli: \(paths[0])")

        // SSL bloğu olmayan bir dosya hiçbir sertifika göstermez — yüklenmesi zararsızdır.
        XCTAssertTrue(Diagnostics.sslCertificatePaths(in: "Listen 8443\n# yorum").isEmpty)
    }

    // MARK: - PHP-FPM portu

    /// `listen` portu okunurken YALNIZCA ilk havuz sayılır ve komşu direktifler karışmaz.
    func testPHPFPMListenPort_ReadsFirstPoolOnly() {
        // Düz durum
        XCTAssertEqual(PHPFPMConfigManager.listenPort(in: """
        [www]
        user = _www
        listen = 127.0.0.1:9083
        """), 9083)

        // `listen.owner` da "listen" ile başlar ama port taşımaz — ilk eşleşme o olmamalı.
        XCTAssertEqual(PHPFPMConfigManager.listenPort(in: """
        [www]
        listen.owner = _www
        listen.group = _www
        listen = 127.0.0.1:9084
        """), 9084)

        // Yorumlanmış satır bir AYAR DEĞİL, örnektir. Homebrew'un stok dosyası bunlarla dolu.
        XCTAssertEqual(PHPFPMConfigManager.listenPort(in: """
        [www]
        ;listen = 127.0.0.1:9000
        listen = 127.0.0.1:9085
        """), 9085)

        // İKİNCİ havuzun portu bu havuza ait değil — okunmaz, uydurulmaz.
        XCTAssertNil(PHPFPMConfigManager.listenPort(in: """
        [www]
        user = _www
        [site2]
        listen = 127.0.0.1:9099
        """))

        XCTAssertNil(PHPFPMConfigManager.listenPort(in: "[www]\nuser = _www"))
    }

    /// **Durum okuması yapılandırma dosyasına YAZMAZ.**
    ///
    /// Gerçek bir hatanın testi. `updatePortsFromConfig` bir port OKUMASIDIR ve içinde
    /// `PHPFPMConfigManager.normalize` çağrılıyordu: açılıştaki durum tazelemesi, çalışan
    /// daemon'un altından `www.conf`u 9000'den 908X'e çeviriyor ve hiçbir şeyi yeniden
    /// başlatmıyordu. Elle brew php kurmuş kullanıcıda dosya yeni portu, süreç eskisini
    /// söylüyor; vhost'lar yeni porta proxy'liyor ve bütün PHP siteleri 502 dönüyordu.
    /// Satır da yeşil kalıyordu, çünkü `alreadyRunning` port doğrulamasını atlıyor.
    ///
    /// Düzeltme başlatma yolunda — daemon'un dosyayı gerçekten okuyacağı an. Bu test
    /// yazımın okuma yoluna geri sızmasını engeller.
    func testStatusRead_DoesNotWriteConfigFiles() throws {
        let files = try appSourceFiles()
        guard let (_, text) = files.first(where: { $0.path.hasSuffix("ServiceManager.swift") }) else {
            throw XCTSkip("ServiceManager.swift okunamadı")
        }
        guard let start = text.range(of: "func updatePortsFromConfig") else {
            throw XCTSkip("updatePortsFromConfig bulunamadı — yeniden adlandırıldıysa test güncellensin")
        }
        // Gövde: sonraki `\n    }` kapanışına kadar (tür düzeyi girinti).
        let rest = text[start.upperBound...]
        let raw = rest.range(of: "\n    }\n").map { String(rest[..<$0.lowerBound]) } ?? String(rest)

        // YORUMLAR SAYILMAZ. Gövdedeki açıklama bu adların NEDEN burada olmadığını
        // anlatıyor ve onları birebir yazıyor; düz arama kendi gerekçesini ihlal sanardı.
        let body = raw.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")

        for yazan in ["normalize", "FileHelper.write", "ConfigFileEditor.patch", "FileHelper.remove"] {
            XCTAssertFalse(body.contains(yazan), """
                           updatePortsFromConfig bir OKUMA yolu ama `\(yazan)` içeriyor. \
                           Yapılandırma dosyasına yazmak, daemon'un onu okuyacağı ana \
                           (başlatma/yeniden başlatma) ait — orada yazılırsa dosya ile \
                           çalışan süreç ayrışır ve siteler 502 döner.
                           """)
        }
    }

    // MARK: - Alan adı silme temizliği

    /// **Silme, alan adının ÜRETEBİLECEĞİ her logu hedefler — seçili sunucununkini değil.**
    ///
    /// `errorLogPath`/`accessLogPath` `webServer`e bakıp TEK yol döndürür ve silme yolu
    /// uzun süre hiç log silmiyordu; her silinen alan adı arkasında dosya bırakıyordu.
    /// Sunucuya göre seçmek de yetmez, iki nedenle: nginx alan adlarına bir de Apache
    /// companion vhost'u yazılıyor (yani httpd altında da log doğabilir), ve kullanıcı
    /// sunucu tercihini sonradan değiştirmiş olabilir — eski sunucunun dosyaları kalır.
    func testDomainDelete_TargetsLogsOfBothWebServers() {
        for server in [WebServer.apache, .nginx] {
            let d = Domain(name: "shop.test", platform: .php, sslEnabled: true, webServer: server)
            let paths = d.allLogPaths

            XCTAssertEqual(Set(paths).count, 4, "\(server): dört ayrı yol beklenir — \(paths)")
            for dir in [PathConfig.httpdLogs, PathConfig.nginxLogs] {
                for kind in ["access", "error"] {
                    XCTAssertTrue(paths.contains("\(dir)/shop.test-\(kind).log"),
                                  "\(server) için \(dir)/shop.test-\(kind).log listede yok")
                }
            }
            // Seçili sunucunun kendi yolları da bu kümenin içinde olmalı; ikisi
            // ayrışırsa silme, arayüzün gösterdiği log dosyasını ıskalar.
            XCTAssertTrue(paths.contains(d.errorLogPath), "\(server): errorLogPath kapsam dışı")
            XCTAssertTrue(paths.contains(d.accessLogPath), "\(server): accessLogPath kapsam dışı")
        }
    }

    /// Silme onayı NE OLDUĞUNU söylemeli: site klasörü KALIR.
    ///
    /// `removeDomain` `sitePath`e bilerek hiç dokunmaz — içinde kullanıcının kendi kodu
    /// var. Ama uyarı yalnızca "silinecek, geri alınamaz" diyordu ve dosyalarının da
    /// gittiğini sandıran tam olarak bu sessizlikti.
    func testDeleteConfirmation_SaysTheSiteFolderSurvives() {
        for (lang, kept) in [("tr", "kalır"), ("en", "stays")] {
            let msg = L10n.catalog["dom.deleteMsg"]?[lang] ?? ""
            XCTAssertFalse(msg.isEmpty, "\(lang): dom.deleteMsg boş")
            XCTAssertTrue(msg.contains(kept),
                          "\(lang): uyarı site klasörünün KALDIĞINI söylemeli — \(msg)")
            XCTAssertEqual(msg.components(separatedBy: "%@").count - 1, 1,
                           "\(lang): tam bir %@ olmalı (alan adı)")
        }
    }

    // MARK: - Menü ve bildirim bağlantıları

    /// Uygulamanın Swift kaynakları — (yol, metin).
    ///
    /// Bu iki testin ölçtüğü şey ÇALIŞTIRILARAK ölçülemiyor: bozuk bir menü öğesi
    /// derlenir, çizilir ve hiçbir şey yapmaz. Kanıt ancak kaynakta.
    private func appSourceFiles() throws -> [(path: String, text: String)] {
        let testDir  = (#filePath as NSString).deletingLastPathComponent
        let repoRoot = ((testDir as NSString).deletingLastPathComponent
                        as NSString).deletingLastPathComponent
        let root = repoRoot + "/macos/BRAMPP"
        guard let walk = FileManager.default.enumerator(atPath: root) else {
            throw XCTSkip("Kaynak ağacı okunamadı: \(root)")
        }
        var out: [(String, String)] = []
        for case let rel as String in walk where rel.hasSuffix(".swift") {
            if let text = FileHelper.readString(root + "/" + rel) { out.append((rel, text)) }
        }
        guard !out.isEmpty else { throw XCTSkip("Kaynak ağacı boş: \(root)") }
        return out
    }

    /// **Aynı komut grubunu hem `replacing:` hem `after:`/`before:` ile hedeflemek YASAK.**
    ///
    /// Gerçek bir hatanın testi. "Güncellemeleri Denetle…" öğesi
    /// `CommandGroup(after: .appInfo)` içindeydi, ama `.appInfo` bir üstte
    /// `CommandGroup(replacing: .appInfo)` ile zaten devralınmıştı. Artık var olmayan
    /// bir gruba "sonra" eklemek SwiftUI'da tanımlı değil: öğe menüde çiziliyor ama
    /// EYLEMİ BAĞLANMIYOR. Tıklamak hiçbir şey yapmıyordu ve derleyici de, çalışma
    /// zamanı da tek bir uyarı vermiyordu.
    func testCommandGroups_DoNotAnchorToAGroupTheyAlsoReplace() throws {
        let pattern = try NSRegularExpression(
            pattern: #"CommandGroup\(\s*(replacing|after|before)\s*:\s*\.(\w+)"#)

        for (path, text) in try appSourceFiles() {
            var replaced = Set<String>(), anchored: [String: String] = [:]
            let ns = text as NSString
            for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let kind  = ns.substring(with: m.range(at: 1))
                let group = ns.substring(with: m.range(at: 2))
                if kind == "replacing" { replaced.insert(group) } else { anchored[group] = kind }
            }
            for (group, kind) in anchored where replaced.contains(group) {
                XCTFail("""
                        \(path): `.\(group)` hem `replacing:` hem `\(kind):` ile hedefleniyor. \
                        Değiştirilmiş bir gruba tutturulan öğe menüde görünür ama eylemi \
                        bağlanmaz — tıklamak sessizce hiçbir şey yapmaz. Öğeyi `replacing:` \
                        bloğunun İÇİNE taşıyın.
                        """)
            }
        }
    }

    /// **Katalogdaki her metnin bir isteyeni olmalı** — ters yön.
    ///
    /// Var olan denetim tek yönlüydü: kodun istediği anahtar katalogda var mı? Ters yön
    /// hiç bakılmıyordu ve 39 çeviri çifti, hiçbir kod yolunun isteyemeyeceği hâlde
    /// katalogda birikmişti. Ölü metnin bedeli yalnızca yer değil: her biri iki dilde
    /// bakım ister ve bir sonraki okuyucuya var olmayan bir ekranı anlatır.
    ///
    /// **ASIL TUZAK — anahtarlar çalışma zamanında BİRLEŞTİRİLEBİLİR.** Düz arama
    /// bunları ölü sanır. Aşağıdaki aileler bilerek muaf; muafiyeti genişletmeden önce
    /// anahtarı gerçekten üreten satırı bul.
    func testCatalog_EveryStringHasSomethingThatAsksForIt() throws {
        // Çalışma zamanında üretilen aileler — her birinin ürettiği yer yazılı.
        let assembled: [NSRegularExpression] = try [
            #"^v\d"#,                            // ServicesTabView:241, PHPExtensionsTabView:288 — t("v\(version)")
            #"^set\.mcp\.scope\..*Desc$"#,        // SettingsView:488 — scope.rawValue + "Desc"
            #"^set\.upd\.channel\."#,             // UpdateManifest:13 — "set.upd.channel.\(rawValue)"
        ].map { try NSRegularExpression(pattern: $0) }

        // BİLEREK bağlanmamış, silinmemiş. İkisi de kendi servisinin ne olduğunu
        // anlatan TEK kullanıcı metni; bağlamak mı düşürmek mi — ürün kararı.
        let deliberatelyUnwired: Set<String> = ["svc.mailpit.hint", "svc.cf.desc"]

        // Kaynak ağacı BİR KEZ taranır. Anahtar başına yeniden taramak, 1200 anahtar ×
        // 90 dosyada testi 30 saniyeye çıkarıyordu.
        //
        // Aranan şey dizgi sabitinin KENDİSİ değil, ANAHTAR ŞEKLİ: tırnak, küçük harfle
        // başlayan noktalı ad, tırnak. Tırnakları çiftleyerek ayrıştırmayı denemek
        // İÇ İÇE GEÇMİŞ dizgilerde çöküyordu — `Text("• \(loc.t("db.adminerTag"))")`
        // satırında dış dizginin açılışı iç anahtarın tırnağıyla eşleşiyor ve anahtar
        // hiç görülmüyordu; dört YAŞAYAN anahtar tam böyle kaybolmuştu. Şekil araması
        // iç içe girmeyi umursamaz. Baştaki `@`, argüman biçimi içindir
        // (`args: ["3", "@log.backup.labelApacheVhost"]`).
        let literal = try NSRegularExpression(pattern: #""@?([a-z][A-Za-z0-9_.-]*)""#)
        var referenced = Set<String>()

        for (_, text) in try appSourceFiles() {
            for line in text.components(separatedBy: .newlines) {
                let ns = line as NSString
                let matches = literal.matches(in: line, range: NSRange(location: 0, length: ns.length))
                // Katalog TANIM satırı (`"anahtar": [...]`) kendini "kullanılmış" saymaz.
                //
                // İki nokta ARAMAK TEK BAŞINA YETMEZ: üçlü operatör aynı görünür.
                // `loc.t(kosul ? "a" : "b")` içinde de ilk sabiti bir iki nokta izler ve
                // bu kural `a`yı ölü ilan ederdi — YAŞAYAN yedi anahtar tam böyle
                // kaybolmuştu. Ayırt eden şey KONUM: tanımda sabit satırın başındadır,
                // üçlüde önünde her zaman çağrının kendisi durur.
                var skipFirst = false
                if let first = matches.first {
                    let before = ns.substring(to: first.range.lowerBound)
                        .trimmingCharacters(in: .whitespaces)
                    let after = ns.substring(from: first.range.upperBound)
                        .trimmingCharacters(in: .whitespaces)
                    skipFirst = before.isEmpty && after.hasPrefix(":")
                }
                for (i, m) in matches.enumerated() where !(i == 0 && skipFirst) {
                    var s = ns.substring(with: m.range(at: 1))
                    // Argüman biçimi: `args: ["3", "@log.backup.labelApacheVhost"]`
                    if s.hasPrefix("@") { s.removeFirst() }
                    referenced.insert(s)
                }
            }
        }

        var orphans: [String] = []
        for key in L10n.catalog.keys.sorted() {
            if deliberatelyUnwired.contains(key) || referenced.contains(key) { continue }
            let range = NSRange(location: 0, length: (key as NSString).length)
            if assembled.contains(where: { $0.firstMatch(in: key, range: range) != nil }) { continue }
            orphans.append(key)
        }

        XCTAssertTrue(orphans.isEmpty, """
                      Katalogda hiçbir kodun isteyemeyeceği \(orphans.count) metin var: \
                      \(orphans.joined(separator: ", ")). Ya kullanın ya silin. \
                      Anahtar çalışma zamanında birleştiriliyorsa onu üreten satırı bulun \
                      ve bu testteki `assembled` listesine gerekçesiyle ekleyin.
                      """)
    }

    /// **Her bildirimin hem göndereni hem dinleyeni olmalı.**
    ///
    /// Yukarıdaki hatanın ALTINDA ikincisi vardı: menü öğesi düzeltildikten sonra bile
    /// hiçbir şey olmuyordu, çünkü gönderilen bildirimi hiçbir gözlemci duymuyordu.
    /// İz kaydı konsolda gönderim satırını iki kez, alım satırını sıfır kez gösterdi.
    /// Tek yönü kalmış bir bildirim derlenir ve sessizce hiçbir iş yapmaz; bu test
    /// o sessizliği derleme zamanına taşır.
    func testNotificationNames_HaveBothASenderAndAListener() throws {
        let files = try appSourceFiles()
        let declPattern = try NSRegularExpression(
            pattern: #"static let (\w+)\s*=\s*Notification\.Name\("#)

        var declared: [String: String] = [:]              // ad → bildirildiği dosya
        for (path, text) in files {
            let ns = text as NSString
            for m in declPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                declared[ns.substring(with: m.range(at: 1))] = path
            }
        }
        XCTAssertFalse(declared.isEmpty, "Hiç bildirim adı bulunamadı — test kendi kendini sınamıyor")

        for (name, declPath) in declared {
            // Bildirimin KENDİ tanım satırı sayılmasın; yalnızca kullanımlar aranır.
            var posts = false, listens = false
            for (_, text) in files {
                if text.contains("post(name: .\(name)") || text.contains("post(name: Notification.Name.\(name)") {
                    posts = true
                }
                if text.contains("publisher(for: .\(name)") || text.contains("forName: .\(name)") {
                    listens = true
                }
            }
            XCTAssertTrue(posts,
                          "\(declPath): `.\(name)` bildiriliyor ama hiçbir yerden GÖNDERİLMİYOR — ölü kod.")
            XCTAssertTrue(listens,
                          "\(declPath): `.\(name)` gönderiliyor ama hiçbir yerde DİNLENMİYOR — "
                        + "gönderen taraf sessizce hiçbir iş yapmaz.")
        }
    }
}
