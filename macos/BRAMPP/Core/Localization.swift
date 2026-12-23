import SwiftUI
import Combine

/// Uygulama dili. Türkçe ve İngilizce desteklenir; Türkçe DIŞINDAKİ tüm sistem
/// dilleri İngilizce'ye düşer (kullanıcının isteği: TR değilse fallback EN).
enum AppLanguage: String, CaseIterable, Identifiable {
    case system   // sistem diline göre otomatik (TR ise Türkçe, değilse İngilizce)
    case tr
    case en

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "Sistem / System"
        case .tr:     return "Türkçe"
        case .en:     return "English"
        }
    }

    /// Bu seçim için efektif dil kodu ("tr" veya "en").
    var effectiveCode: String {
        switch self {
        case .tr: return "tr"
        case .en: return "en"
        case .system:
            // Sistem tercih dilinin ilk kodu "tr" ise Türkçe, aksi halde İngilizce (fallback)
            let pref = Locale.preferredLanguages.first ?? "en"
            return pref.lowercased().hasPrefix("tr") ? "tr" : "en"
        }
    }
}

/// Çalışma zamanında dil değiştirilebilen basit yerelleştirici.
/// Kullanım:  @EnvironmentObject var loc: Localizer   →   loc.t("key")
/// ObservableObject olduğundan dil değişince tüm gözlemci view'lar yeniden çizilir.
@MainActor
final class Localizer: ObservableObject {
    static let shared = Localizer()

    @Published private(set) var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: Self.key) }
    }

    private static let key = "appLanguage"

    private init() {
        let raw = UserDefaults.standard.string(forKey: Self.key) ?? AppLanguage.system.rawValue
        self.language = AppLanguage(rawValue: raw) ?? .system
    }

    func setLanguage(_ lang: AppLanguage) { language = lang }

    /// Efektif dil kodu ("tr" / "en").
    var code: String { language.effectiveCode }

    /// Anahtarı geçerli dile çevirir. Anahtar/dil bulunamazsa: EN → TR → anahtarın kendisi.
    func t(_ key: String) -> String {
        guard let entry = L10n.catalog[key] else {
            #if DEBUG
            return "⟨\(key)⟩"   // eksik anahtar geliştirmede görünür olsun
            #else
            return key
            #endif
        }
        return entry[code] ?? entry["en"] ?? entry["tr"] ?? key
    }
}

/// String katalogu: anahtar → [dilKodu: metin].
/// Yeni metin eklemek için buraya bir satır ekleyip view'da `loc.t("anahtar")` çağır.
/// NOT: Uygulamanın tamamı henüz bu sisteme taşınMADI — sekme başlıkları, Yardım ve
/// dil ayarı çevrilidir; geri kalan yüzeyler kademeli olarak taşınacaktır.
enum L10n {
    static let catalog: [String: [String: String]] = [

        // ── İkinci çeviri turu: fonksiyon-argümanı / durum / uyarı metinleri ──
        "common.select":  ["tr": "Seç", "en": "Choose"],
        "common.edit":    ["tr": "Düzenle", "en": "Edit"],

        // DomainsTabView (dom.running / dom.notRunning / dom.bodyNginx zaten var — yeniden kullanılır)
        "dom.runCommand": ["tr": "Çalıştırma Komutu", "en": "Run Command"],
        "dom.portRange":  ["tr": "Port 1–65535 aralığında olmalı", "en": "Port must be between 1 and 65535"],
        "dom.portInUse":  ["tr": "Bu portu başka bir domain kullanıyor", "en": "This port is already used by another domain"],
        "dom.docRootInvalid": ["tr": "Klasör yolu tırnak, $, ;, { } veya satır sonu içeremez", "en": "Folder path cannot contain quotes, $, ;, { } or line breaks"],
        "dom.portProxyHint": ["tr": "%@ bu porta reverse proxy yapar", "en": "%@ reverse-proxies to this port"],
        "dom.grpcOn":     ["tr": "grpc_pass kullanılır — HTTP/2 otomatik etkinleştirilir, WebSocket devre dışı bırakılır", "en": "grpc_pass is used — HTTP/2 is auto-enabled, WebSocket is disabled"],
        "dom.portsNginxHint": ["tr": "HTTP :8080  ·  HTTPS :8443  —  Node.js ve .NET için önerilir", "en": "HTTP :8080  ·  HTTPS :8443  —  recommended for Node.js and .NET"],
        "dom.versionNotInstalled": ["tr": "%@  — kurulu değil", "en": "%@  — not installed"],
        "set.persistLog":     ["tr": "Konsolu diske kaydet", "en": "Save the console to disk"],
        "set.persistLogDesc": ["tr": "Satırlar günlük dosyalara yazılır, 7 gün sonra silinir — geçmişe dönük hata ayıklama ve MCP log okuması için", "en": "Lines are written to daily files and deleted after 7 days — for looking back and for MCP log reads"],
        "dom.share.badgeLive":["tr": "YAYINDA", "en": "LIVE"],
        "dom.share.copied":   ["tr": "Kopyalandı", "en": "Copied"],
        "dom.share.live":     ["tr": "Yayında — karekodu görmek veya durdurmak için tıklayın", "en": "Live — click to see the QR code or stop it"],
        "dom.share.off":      ["tr": "Yayın kapalı — paylaşmak için tıklayın", "en": "Not shared — click to share"],
        "dom.share.stop":     ["tr": "Paylaşımı durdur", "en": "Stop sharing"],
        "dom.share.title":    ["tr": "Siteyi internete aç", "en": "Put the site on the internet"],
        "dom.share.warn":     ["tr": "Bu adres HERKESE AÇIKTIR. Adresi bilen herkes sitenize girebilir — sitede kimlik doğrulaması yoksa veriler de dâhil. Cloudflare hesabı gerekmez; adres geçicidir ve paylaşımı durdurunca ölür.", "en": "This address is PUBLIC. Anyone who has it can reach your site — including its data, if the site has no authentication. No Cloudflare account is needed; the address is temporary and dies when you stop sharing."],
        "dom.share.target":   ["tr": "Yerel hedef", "en": "Local target"],
        "dom.share.public":   ["tr": "Herkese açık adres", "en": "Public address"],
        "dom.share.starting": ["tr": "Tünel açılıyor…", "en": "Opening the tunnel…"],
        "dom.share.startingHint":["tr": "Cloudflare adres atıyor — genellikle 10 saniyeden kısa sürer.", "en": "Cloudflare is assigning an address — usually under 10 seconds."],
        "dom.share.start":    ["tr": "Paylaşımı başlat", "en": "Start sharing"],
        "dom.share.copy":     ["tr": "Adresi kopyala", "en": "Copy the address"],
        "dom.share.qr":       ["tr": "Telefonla açmak için kodu okutun", "en": "Scan the code to open it on a phone"],
        "diag.title":   ["tr": "Ortam Teşhisi", "en": "Environment Diagnostics"],
        "diag.sub":     ["tr": "Portlar, yapılandırma, sertifika ve hosts dosyası", "en": "Ports, configuration, certificates and the hosts file"],
        "diag.running": ["tr": "Denetimler çalışıyor…", "en": "Running the checks…"],
        "diag.clean":   ["tr": "SORUN YOK", "en": "ALL CLEAR"],
        "diag.count":   ["tr": "%d bulgu", "en": "%d findings"],
        "diag.rerun":   ["tr": "Yeniden çalıştır", "en": "Run again"],
        "diag.lastRun": ["tr": "Son çalıştırma: %@", "en": "Last run: %@"],
        "diag.menu":    ["tr": "Teşhis", "en": "Diagnostics"],
        "php.prof.title":       ["tr": "Profilleyici", "en": "Profiler"],
        "php.prof.on":          ["tr": "AÇIK", "en": "ON"],
        "php.prof.desc":        ["tr": "Xdebug'ın profil kipini buradan açıp kapatabilirsiniz; php.ini elle düzenlenmez. Çıktılar cachegrind biçiminde üretilir ve qcachegrind/KCachegrind ile açılır.", "en": "Turn Xdebug's profile mode on and off here instead of editing php.ini by hand. Output is written in cachegrind format, which qcachegrind/KCachegrind opens."],
        "php.prof.enable":      ["tr": "Profilleyiciyi aç", "en": "Enable the profiler"],
        "php.prof.always":      ["tr": "Her isteği profille", "en": "Profile every request"],
        "php.prof.alwaysNote":  ["tr": "Kapalıyken yalnızca XDEBUG_TRIGGER taşıyan istekler ölçülür — sitenin geri kalanı normal hızda çalışır. Açarsanız her istek yavaşlar ve disk hızla dolar.", "en": "While off, only requests carrying XDEBUG_TRIGGER are measured — the rest of the site runs at normal speed. Turn it on and every request slows down and the disk fills fast."],
        "php.prof.needsXdebug": ["tr": "Profilleyici Xdebug'a bağlıdır. Yukarıdaki listeden bu PHP sürümü için xdebug eklentisini etkinleştirin.", "en": "The profiler needs Xdebug. Enable the xdebug extension for this PHP version in the list above."],
        "php.prof.restart":     ["tr": "Ayar php.ini'ye yazıldı. Web isteklerinde geçerli olması için bu sürümün PHP-FPM servisini yeniden başlatın.", "en": "The setting was written to php.ini. Restart this version's PHP-FPM service for it to apply to web requests."],
        "php.prof.howTrigger":  ["tr": "Ölçmek istediğiniz isteğe XDEBUG_TRIGGER ekleyin — örneğin: https://projem.test/?XDEBUG_TRIGGER=1", "en": "Add XDEBUG_TRIGGER to the request you want to measure — for example: https://myproject.test/?XDEBUG_TRIGGER=1"],
        "php.prof.files":       ["tr": "Profil dosyaları", "en": "Profile files"],
        "php.prof.none":        ["tr": "Henüz profil üretilmedi.", "en": "No profiles produced yet."],
        "php.prof.folder":      ["tr": "Klasörü aç", "en": "Open the folder"],
        "php.prof.clear":       ["tr": "Tümünü sil", "en": "Delete all"],
        "php.prof.clearTitle":  ["tr": "Profil dosyaları silinsin mi?", "en": "Delete the profile files?"],
        "php.prof.clearMsg":    ["tr": "Üretilmiş tüm cachegrind dosyaları silinecek. Bu işlem geri alınamaz.", "en": "Every cachegrind file produced so far will be deleted. This cannot be undone."],
        "php.prof.more":        ["tr": "…ve %d dosya daha", "en": "…and %d more files"],
        "cat.mail":          ["tr": "Posta", "en": "Mail"],
        "svc.mailpit.open":  ["tr": "Posta kutusunu aç", "en": "Open the mailbox"],
        "svc.mailpit.hint":  ["tr": "SMTP 127.0.0.1:1025 — uygulamanız buraya gönderir, posta dışarı ÇIKMAZ", "en": "SMTP 127.0.0.1:1025 — your app sends here and no mail leaves the machine"],
        "cat.sharing":        ["tr": "Paylaşım", "en": "Sharing"],
        "svc.cf.desc":        ["tr": "Yerel siteyi geçici, herkese açık bir adrese çıkarır. Sürekli çalışmaz — yalnızca bir paylaşım açıkken yaşar.", "en": "Puts a local site on a temporary public address. It does not run continuously — it lives only while a share is open."],
        "svc.cf.activeOne":   ["tr": "1 yayın açık: %@", "en": "1 share open: %@"],
        "svc.cf.activeMany":  ["tr": "%d yayın açık: %@", "en": "%d shares open: %@"],
        "svc.cf.idle":        ["tr": "Açık yayın yok", "en": "No shares open"],
        "svc.cf.stopAllHelp": ["tr": "Açık tüm paylaşımları kapatır. Herkese açık adresler ölür; yeniden paylaşırsanız yeni adres alırsınız.", "en": "Closes every open share. The public addresses die; sharing again gives you new ones."],
        "dom.share.needsInstall": ["tr": "cloudflared kurulu değil — Servisler sekmesinden kurun", "en": "cloudflared is not installed — install it from the Services tab"],
        "share.port.title":    ["tr": "Yerel bir portu paylaş", "en": "Share a local port"],
        "share.port.hint":     ["tr": "BRAMPP'ta alan adı olmayan bir geliştirme sunucusunu paylaşın — örneğin npm run dev ile 5173'te çalışan uygulamanızı.", "en": "Share a dev server that has no BRAMPP domain — for example the app npm run dev is serving on 5173."],
        "share.port.label":    ["tr": "Port", "en": "Port"],
        "share.port.range":    ["tr": "Geçerli bir port girin (1–65535).", "en": "Enter a valid port (1–65535)."],
        "share.port.reserved": ["tr": "Bu port %@ servisine ait. Veritabanı ve önbellek servisleri internete açılmaz — üstelik tünel yalnızca HTTP taşır, istemci zaten bağlanamaz.", "en": "That port belongs to %@. Database and cache services are not put on the internet — and the tunnel only carries HTTP, so a client could not connect anyway."],
        "share.port.closed":   ["tr": "Bu portu dinleyen bir şey yok. Paylaşılan adres boş dönerdi — önce sunucuyu başlatın.", "en": "Nothing is listening on that port. The shared address would return nothing — start the server first."],
        "share.port.menu":     ["tr": "Port paylaş", "en": "Share a port"],
        "dom.log.empty":     ["tr": "Henüz log yok — uygulama ilk başlatıldığında burada görünecek.", "en": "No log yet — it appears here once the app starts for the first time."],
        "dom.share.blocked":      ["tr": "Bu site şu anda paylaşılamaz", "en": "This site cannot be shared right now"],
        "dom.share.blockDisabled":["tr": "Alan adı devre dışı — önce Alan Adları sekmesinden etkinleştirin.", "en": "The domain is disabled — enable it on the Domains tab first."],
        "dom.share.blockServer":  ["tr": "%@ çalışmıyor. Siteyi sunacak bir sunucu olmadan paylaşılan adres boş döner — Servisler sekmesinden başlatın.", "en": "%@ is not running. With nothing serving the site the shared address returns nothing — start it on the Services tab."],
        "dom.share.blockApp":     ["tr": "Arka plan uygulaması çalışmıyor. Bu hâlde paylaşırsanız ziyaretçi 502 görür — domain satırındaki ▶︎ ile başlatın.", "en": "The app behind this domain is not running. Shared like this, visitors get a 502 — start it with the ▶︎ button on the domain row."],
        "dom.share.recheck":      ["tr": "Yeniden denetle", "en": "Check again"],
        "dom.share.needsCf":  ["tr": "Paylaşım için cloudflared gerekiyor", "en": "Sharing needs cloudflared"],
        "dom.share.install":  ["tr": "cloudflared kur", "en": "Install cloudflared"],
        "menu.stopAllShares": ["tr": "Tüm paylaşımları durdur", "en": "Stop all sharing"],

        // DomainManager uyarıları — bunlar Swift içinde SABİT TÜRKÇE yazılıydı, yani
        // İngilizce arayüzde de Türkçe görünüyordu. Birden çok argüman alan metinlerde
        // konumlu belirteç (%1$@) kullanılır: argüman sırası dile göre değişebilir.
        "dom.alert.invalidName.title": ["tr": "Geçersiz Domain Adı", "en": "Invalid Domain Name"],
        "dom.alert.invalidName.msg": [
            "tr": "'%@' geçerli bir alan adı değil. Örnek: projem.test, api.test\n\nBoşluk, tırnak veya slash kullanmayın.",
            "en": "'%@' is not a valid domain name. Example: myproject.test, api.test\n\nDo not use spaces, quotes or slashes."],
        "dom.alert.reservedName.title": ["tr": "Sistem Adı Kullanılamaz", "en": "Reserved System Name"],
        "dom.alert.reservedName.msg": [
            "tr": "'%@' sistem tarafından ayrılmış bir addır (localhost, broadcasthost, IP adresleri…). Bu adla domain oluşturmak macOS'un /etc/hosts dosyasını ve paylaşılan localhost SSL sertifikasını bozar.\n\nÖrnek geçerli ad: projem.test, api.test",
            "en": "'%@' is reserved by the system (localhost, broadcasthost, IP addresses…). Creating a domain with this name would break the macOS /etc/hosts file and the shared localhost SSL certificate.\n\nValid example: myproject.test, api.test"],
        "dom.alert.duplicateName.title": ["tr": "Domain Zaten Var", "en": "Domain Already Exists"],
        "dom.alert.duplicateName.msg": [
            "tr": "'%@' adında bir domain zaten kayıtlı. Farklı bir ad kullanın veya mevcut domaini düzenleyin.",
            "en": "A domain named '%@' is already registered. Use a different name, or edit the existing one."],
        "dom.alert.dotnetMissing.title": ["tr": ".NET SDK Bulunamadı", "en": ".NET SDK Not Found"],
        "dom.alert.dotnetMissing.msg": [
            "tr": "'%@' için .NET SDK kurulu değil.\n\nServisler sekmesinden bir .NET sürümü (örn. .NET 9) kurup domaini tekrar başlatın.",
            "en": "No .NET SDK is installed for '%@'.\n\nInstall a .NET version (e.g. .NET 9) from the Services tab, then start the domain again."],
        "dom.alert.dotnetNoProject.title": ["tr": "Klasörde .NET Projesi Yok", "en": "No .NET Project in the Folder"],
        "dom.alert.dotnetNoProject.msg": [
            "tr": "%@ klasöründe dosyalar var ama .csproj yok. Dosyalarınıza dokunulmadı.\n\nProje bir alt klasördeyse ya da yayımlanmış bir uygulamaysa Başlatma Komutu'nu ona göre yazın:\ndotnet run --no-launch-profile --project src/Web\ndotnet Uygulama.dll\n\nHazır şablonla başlamak için boş bir klasör seçin.",
            "en": "%@ contains files but no .csproj. Your files were left untouched.\n\nIf the project is in a subfolder, or this is a published app, set the Start Command to match:\ndotnet run --no-launch-profile --project src/Web\ndotnet MyApp.dll\n\nTo start from the ready-made template, choose an empty folder."],

        // Sağlık kontrolü sonucu — dört dalın da başlığı ve mesajı
        "dom.health.ok.title": ["tr": "✅ %@ Çalışıyor", "en": "✅ %@ is up"],
        "dom.health.ok.msg": [
            "tr": "Site yanıt veriyor — HTTP %1$@\n%2$@",
            "en": "The site is responding — HTTP %1$@\n%2$@"],
        "dom.health.unreachable.title": ["tr": "❌ %@ Erişilemiyor", "en": "❌ %@ is unreachable"],
        "dom.health.unreachable.msg": [
            "tr": "Bağlantı kurulamadı.\n\nKontrol edin:\n• %@ çalışıyor mu? (Servisler sekmesi)\n• /etc/hosts kaydı var mı?\n• SSL sertifikası mevcut mu?",
            "en": "Could not connect.\n\nCheck:\n• Is %@ running? (Services tab)\n• Is there an /etc/hosts entry?\n• Does the SSL certificate exist?"],
        "dom.health.backendDown.title": ["tr": "⚠️ Uygulama Çalışmıyor (HTTP %@)", "en": "⚠️ App Not Running (HTTP %@)"],
        "dom.health.backendDown.msg": [
            "tr": "Web sunucusu ayakta ama arkadaki uygulama yanıt vermiyor.\n\nDomain satırındaki ▶︎ butonuyla uygulamayı başlatın.",
            "en": "The web server is up, but the app behind it is not responding.\n\nStart it with the ▶︎ button on the domain row."],
        "dom.health.unexpected.title": ["tr": "⚠️ %1$@ — HTTP %2$@", "en": "⚠️ %1$@ — HTTP %2$@"],
        "dom.health.unexpected.msg": [
            "tr": "Site yanıt verdi ama beklenmeyen durum kodu döndü: HTTP %1$@\n%2$@",
            "en": "The site responded with an unexpected status code: HTTP %1$@\n%2$@"],

        // LogsTabView
        "logs.lineCount":         ["tr": "%d satır", "en": "%d lines"],
        "logs.lineCountFiltered": ["tr": "%d/%d satır", "en": "%d/%d lines"],

        // ServicesTabView
        "svc.pmaOpenHelp":     ["tr": "phpMyAdmin'i tarayıcıda aç", "en": "Open phpMyAdmin in browser"],
        "svc.mariadbNotRunning": ["tr": "MariaDB çalışmıyor", "en": "MariaDB is not running"],
        "svc.pgNotRunning":    ["tr": "PostgreSQL çalışmıyor", "en": "PostgreSQL is not running"],

        // DatabaseTabView — Adminer bağlantı ipuçları
        "db.adminerHintMysql": ["tr": "Giriş — Sistem: MySQL · Sunucu: 127.0.0.1:3306 · Kullanıcı: root (parola boş)", "en": "Login — System: MySQL · Server: 127.0.0.1:3306 · User: root (empty password)"],
        "db.adminerHintPg":    ["tr": "Giriş — Sistem: PostgreSQL · Sunucu: %@ · Kullanıcı: postgres", "en": "Login — System: PostgreSQL · Server: %@ · User: postgres"],
        // DatabaseTabView — hata uyarıları (dbErrorMessage)
        "db.backupFailed":  ["tr": "Yedek alınamadı: %@", "en": "Backup failed: %@"],
        "db.restoreFailed": ["tr": "Geri yükleme başarısız: %@", "en": "Restore failed: %@"],
        "db.createFailed":  ["tr": "Veritabanı oluşturulamadı: %@", "en": "Could not create database: %@"],
        "db.dropFailed":    ["tr": "Veritabanı silinemedi: %@", "en": "Could not drop database: %@"],
        "db.myCnfWriteFailed": ["tr": "my.cnf yazılamadı: %@", "en": "Could not write my.cnf: %@"],
        "db.redisReadFailed":  ["tr": "redis.conf okunamadı: %@", "en": "Could not read redis.conf: %@"],
        "db.redisWriteFailed": ["tr": "redis.conf yazılamadı", "en": "Could not write redis.conf"],
        "db.dumpSavePrompt":   ["tr": "'%@' veritabanının dökümü nereye kaydedilsin?", "en": "Where should the dump of database '%@' be saved?"],
        "db.restorePickPrompt": ["tr": "Geri yüklenecek .sql dökümünü seçin", "en": "Choose the .sql dump to restore"],
        // DatabaseTabView — ayar açıklamaları
        "dbset.maxConn":      ["tr": "Maks bağlantı sayısı", "en": "Max connections"],
        "dbset.sharedBuffers": ["tr": "Paylaşımlı bellek", "en": "Shared memory"],
        "dbset.workMem":      ["tr": "Sorgu başına bellek", "en": "Memory per query"],
        "dbset.maintMem":     ["tr": "Bakım belleği", "en": "Maintenance memory"],
        "dbset.listenAddr":   ["tr": "Dinleme adresleri", "en": "Listen addresses"],
        "dbset.innodbPool":   ["tr": "InnoDB tampon havuzu", "en": "InnoDB buffer pool"],
        "dbset.maxPacket":    ["tr": "Maks paket boyutu", "en": "Max packet size"],
        "dbset.innodbLog":    ["tr": "InnoDB log dosya boyutu", "en": "InnoDB log file size"],
        "dbset.charset":      ["tr": "Sunucu karakter seti", "en": "Server character set"],
        "dbset.maxMem":       ["tr": "Maks bellek (0 = sınırsız)", "en": "Max memory (0 = unlimited)"],
        "dbset.evictPolicy":  ["tr": "Bellek dolunca politika", "en": "Eviction policy"],
        "dbset.aof":          ["tr": "AOF kalıcılığı (yes/no)", "en": "AOF persistence (yes/no)"],
        "dbset.idleTimeout":  ["tr": "Boşta bağlantı zaman aşımı (sn)", "en": "Idle connection timeout (s)"],
        "dbset.dbCount":      ["tr": "Veritabanı sayısı", "en": "Number of databases"],

        // SettingsView — yol/dizin etiketleri
        "set.pathSites":      ["tr": "Sites klasörü", "en": "Sites folder"],
        "set.pathNginxConf":  ["tr": "Nginx yapılandırma", "en": "Nginx configuration"],
        "set.pathApacheConf": ["tr": "Apache yapılandırma", "en": "Apache configuration"],
        "set.pathPhpIni":     ["tr": "PHP yapılandırması (%@)", "en": "PHP configuration (%@)"],
        "set.pathHosts":      ["tr": "hosts dosyası", "en": "hosts file"],
        "set.pathAppSupport": ["tr": "Uygulama desteği", "en": "Application support"],
        "set.pickSitesMsg":   ["tr": "Yeni domainlerin oluşturulacağı klasörü seçin", "en": "Choose the folder where new domains will be created"],
        // SettingsView — SSL paneli
        "set.ssl.brewMissing":    ["tr": "Homebrew kurulu değil", "en": "Homebrew not installed"],
        "set.ssl.brewMissingSub": ["tr": "SSL sertifikaları için Homebrew gereklidir.", "en": "Homebrew is required for SSL certificates."],
        "set.ssl.mkcertOk":       ["tr": "mkcert kurulu", "en": "mkcert installed"],
        "set.ssl.mkcertMissing":  ["tr": "mkcert kurulu değil", "en": "mkcert not installed"],
        "set.ssl.mkcertMissingSub": ["tr": "Yerel SSL sertifikaları için mkcert gereklidir.", "en": "mkcert is required for local SSL certificates."],
        "set.ssl.caOk":           ["tr": "Sertifika otoritesi oluşturulmuş", "en": "Certificate authority created"],
        "set.ssl.caMissing":      ["tr": "Sertifika otoritesi oluşturulmamış", "en": "Certificate authority not created"],
        "set.ssl.caMissingSub":   ["tr": "Sertifika otoritesi henüz oluşturulmamış.", "en": "The certificate authority has not been created yet."],
        "set.ssl.trusted":        ["tr": "Sistem tarafından güvenilir", "en": "Trusted by the system"],
        "set.ssl.untrusted":      ["tr": "Sistem tarafından güvenilir değil", "en": "Not trusted by the system"],
        "set.ssl.untrustedSub":   ["tr": "Sertifika otoritesi sisteme henüz eklenmemiş.", "en": "The certificate authority has not been added to the system yet."],
        "set.ssl.installMkcert":  ["tr": "mkcert'i Kur", "en": "Install mkcert"],
        "set.ssl.installMkcertSub": ["tr": "Homebrew üzerinden mkcert ve NSS kurulumu yapılır.", "en": "Installs mkcert and NSS via Homebrew."],
        "set.ssl.installCA":      ["tr": "Sertifika Otoritesini Kur", "en": "Install Certificate Authority"],
        "set.ssl.installCASub":   ["tr": "Yerel CA oluşturulur ve sisteme güvenilir olarak eklenir.", "en": "A local CA is created and added to the system as trusted."],
        "set.ssl.setup":          ["tr": "Kurulum", "en": "Setup"],
        "set.ssl.certDir":        ["tr": "Sertifika Dizini", "en": "Certificate Directory"],

        // ── Eksik kalan yüzeyler (toplu çeviri turu) ──
        // ContentView — yedek/konsol
        "cv.restoreConfirmFull": ["tr": "'%@' yedeği geri yüklenecek. Mevcut ayarlar değişecek. Uygulamayı yeniden başlatmanız önerilir.", "en": "The '%@' backup will be restored. Current settings will change. Restarting the app is recommended."],
        "cv.backupNow":          ["tr": "Şimdi Yedekle", "en": "Back Up Now"],
        "cv.export":             ["tr": "Dışa Aktar", "en": "Export"],
        "cv.import":             ["tr": "İçe Aktar", "en": "Import"],
        "cv.copyAllHelp":        ["tr": "Tüm konsol çıktısını kopyala", "en": "Copy all console output"],
        "cv.copyMessage":        ["tr": "Mesajı Kopyala", "en": "Copy Message"],
        "cv.copyWholeLine":      ["tr": "Satırın Tamamını Kopyala", "en": "Copy Entire Line"],

        // SettingsView
        "set.autoStartNote":  ["tr": "Başlatma: Apache/Nginx başlatıldığında domainlerin kullandığı PHP-FPM sürümleri de başlatılır. Durdurma: Apache veya Nginx tamamen durduğunda etkinleşir; diğer web sunucusu hâlâ çalışıyorsa durdurma yapılmaz.", "en": "Start: when Apache/Nginx starts, the PHP-FPM versions used by domains are started too. Stop: takes effect when Apache or Nginx fully stops; if the other web server is still running, no stop is performed."],
        "set.autoConfirmNote": ["tr": "brew kurulum sırasında \"Do you want to proceed? [y/N]\" sorduğunda, kurulum penceresinden elle y/n yazabilirsiniz. Otomatik onay açıksa, süre dolunca otomatik 'y' gönderilir. Kapalıysa yanıtı siz vermelisiniz.", "en": "When brew asks \"Do you want to proceed? [y/N]\" during installation, you can type y/n manually in the install window. If auto-confirm is on, a 'y' is sent automatically when the timer expires. If off, you must answer yourself."],
        "set.sslAllReady":    ["tr": "Her şey hazır", "en": "Everything is ready"],
        "set.sslManageHint":  ["tr": "SSL sertifikaları Alan Adları sekmesinden yönetilebilir.", "en": "SSL certificates can be managed from the Domains tab."],

        // ServicesTabView
        "svc.startAllHelp":   ["tr": "Kurulu ve durmuş tüm servisleri başlatır", "en": "Starts all installed, stopped services"],
        "svc.stopAllHelp":    ["tr": "Çalışan tüm servisleri durdurur", "en": "Stops all running services"],
        "svc.refreshHelp":    ["tr": "Servis durumlarını yenile", "en": "Refresh service statuses"],
        // Yeni sürüm denetimi — yalnızca elle
        "svc.upd.check":     ["tr": "Sürümleri denetle", "en": "Check versions"],
        "svc.upd.checkHelp": ["tr": "Homebrew'un paket listesini yeniler (brew update) ve kurulu servislerin yeni sürümlerini gösterir. Hiçbir şeyi güncellemez.",
                              "en": "Refreshes Homebrew's package list (brew update) and shows newer versions of the installed services. Upgrades nothing."],
        "svc.upd.none":      ["tr": "Servisler güncel", "en": "Services up to date"],
        "svc.upd.count":     ["tr": "%d yeni sürüm", "en": "%d new versions"],
        "svc.upd.failed":    ["tr": "Denetim eksik kaldı", "en": "Check incomplete"],
        "svc.upd.untrusted": ["tr": "%@ denetlenemedi, Homebrew bu paketin deposuna güvenmiyor. Güveniyorsanız Terminal'de: %@",
                              "en": "%@ could not be checked because Homebrew does not trust its repository. If you trust it, run in Terminal: %@"],
        "svc.upd.badge":     ["tr": "Yeni sürüm: %@", "en": "New version: %@"],
        "svc.upd.badgeHelp": ["tr": "%@ → %@ — neyin değişeceğini gösterir, onaysız güncellemez",
                              "en": "%@ → %@ — shows what will change; upgrades only after you confirm"],
        "svc.upd.moved":     ["tr": "Ayrı pakete geçti", "en": "Moved to its own package"],
        "svc.upd.movedHelp": ["tr": "%@ güncellemeleri artık ayrı bir Homebrew paketinden geliyor — ne yapılacağını gösterir",
                              "en": "Updates for %@ now come from a separate Homebrew package — shows what to do"],
        "svc.upd.tables":     ["tr": "Tabloları güncelle", "en": "Update tables"],
        "svc.upd.tablesHelp": ["tr": "MariaDB yükseltilmiş ama sistem tabloları eski sürümden kalma (mariadb-upgrade çalıştırılmamış)",
                               "en": "MariaDB was upgraded but its system tables are from the older version (mariadb-upgrade was not run)"],
        // Yükseltme onayı
        "brewup.title":       ["tr": "%@ güncellensin mi?", "en": "Upgrade %@?"],
        "brewup.count":       ["tr": "%d paket", "en": "%d packages"],
        "brewup.tablesTitle": ["tr": "MariaDB tabloları güncellensin mi?", "en": "Update the MariaDB tables?"],
        "brewup.start":       ["tr": "Güncelle", "en": "Upgrade"],
        "brewup.busy":        ["tr": "Başka bir işlem sürüyor. Bitince başlatabilirsiniz.", "en": "Another operation is running. You can start when it finishes."],
        "brewup.new":         ["tr": "yeni: %@", "en": "new: %@"],
        "brewup.partial":     ["tr": "Homebrew'un önizlemesi okunamadı: bunlara bağlı başka paketler de güncellenebilir.",
                               "en": "Homebrew's preview could not be read: other packages that depend on these may be upgraded too."],
        "brewup.source":      ["tr": "Hazır paketi yok, bu Mac'te derlenecek (uzun sürebilir): %@",
                               "en": "No ready-made package; will be compiled on this Mac (may take long): %@"],
        "brewup.restarts":    ["tr": "Yeniden başlatılacak, bu sırada birkaç saniye yanıt vermeyecek: %@",
                               "en": "Will be restarted and will not answer for a few seconds: %@"],
        "brewup.mariadb":     ["tr": "Önce bütün MariaDB veritabanları yedeklenir; biri bile yedeklenemezse hiçbir şey değiştirilmez. Güncellemeden sonra tablolar yeni sürüme uyarlanır (mariadb-upgrade). Eski sürüme geri dönülemez.",
                               "en": "All MariaDB databases are backed up first; if any backup fails, nothing is changed. After the upgrade the tables are adapted to the new version (mariadb-upgrade). There is no way back to the old version."],
        "brewup.mariadbTables": ["tr": "Önce bütün MariaDB veritabanları yedeklenir, sonra tablolar kurulu sürüme uyarlanır (mariadb-upgrade). Paket güncellenmez.",
                                 "en": "All MariaDB databases are backed up first, then the tables are adapted to the installed version (mariadb-upgrade). No package is upgraded."],
        "brewup.obstacle.preview":  ["tr": "Homebrew ne yapacağını bildiremedi: %@", "en": "Homebrew could not tell what it would do: %@"],
        "brewup.obstacle.replaces": ["tr": "%1$@ bu Mac'te “%2$@” paketinden çalışıyor. Güncelleme o paketi %3$@ yapar ve %1$@ ortadan kalkar. Önce Terminal'de %1$@ sürümünü kendi paketine geçirin:\n%4$@",
                                     "en": "%1$@ runs from the “%2$@” package on this Mac. The upgrade would turn that package into %3$@ and %1$@ would be gone. First move %1$@ to its own package in Terminal:\n%4$@"],
        "brewup.obstacle.mariadb":  ["tr": "MariaDB'ye bağlanılamadığı için yedek alınamaz: %@\nServisi başlatın. root parolalıysa parolayı ~/.my.cnf dosyasında [client] bölümüne yazın.",
                                     "en": "No backup can be made because MariaDB cannot be reached: %@\nStart the service. If root has a password, put it in the [client] section of ~/.my.cnf."],
        "brewup.otherServer": ["tr": "3306 portunda Homebrew'un MariaDB'si değil, başka bir sunucu yanıt veriyor: %@ (%@)",
                               "en": "Port 3306 is answered by another server, not Homebrew's MariaDB: %@ (%@)"],
        // Yükseltme penceresinin satırları
        "brewup.run.title":        ["tr": "%@ güncelleniyor", "en": "Upgrading %@"],
        "brewup.run.tablesTitle":  ["tr": "MariaDB tabloları güncelleniyor", "en": "Updating the MariaDB tables"],
        "brewup.run.backup":       ["tr": "Veritabanları yedekleniyor → %@", "en": "Backing up the databases → %@"],
        "brewup.run.backupSkipped": ["tr": "Yedeğe girmedi: %@", "en": "Left out of the backup: %@"],
        "brewup.run.backupHistory": ["tr": "Şu sürümlü tabloların geçmişi yedeğe girmedi, yalnızca güncel satırları var: %@", "en": "The history of these system-versioned tables is not in the backup, only their current rows: %@"],
        "brewup.run.backupRoutines": ["tr": "Sistem tabloları eski sürümden kaldığı için saklı yordamlar veritabanı dosyalarına yazılamadı, ham tabloları %@ dosyasında. Yordam kullanan görünümler yedekte yok.",
                                      "en": "The system tables are from an older version, so stored routines could not be written to the database files; their raw table is in %@. Views that use routines are not in the backup."],
        "brewup.run.backupFailed": ["tr": "Yedek alınamadı, hiçbir şey değiştirilmedi. %@: %@", "en": "Backup failed, nothing was changed. %@: %@"],
        "brewup.run.noSpace":      ["tr": "Yedek için yer yok, hiçbir şey değiştirilmedi. Gereken: %@, boş: %@", "en": "Not enough space for the backup, nothing was changed. Needed: %@, free: %@"],
        "brewup.run.backupKept":   ["tr": "%d veritabanının tamamı yerinde. Yedek: %@", "en": "All %d databases are in place. Backup: %@"],
        "brewup.run.packages":     ["tr": "Paketler güncelleniyor", "en": "Upgrading the packages"],
        "brewup.run.packagesFailed": ["tr": "Homebrew hata bildirdi (kod %d). Güncellenen servislerle devam ediliyor.", "en": "Homebrew reported an error (code %d). Continuing with the services that were upgraded."],
        "brewup.run.restarting":   ["tr": "%@ yeniden başlatılıyor", "en": "Restarting %@"],
        "brewup.run.restarted":    ["tr": "%@ yeni sürümle çalışıyor", "en": "%@ is running the new version"],
        "brewup.run.restartFailed": ["tr": "%@ yeniden başlatılamadı, eski sürüm çalışıyor olabilir. Nedeni Konsol'da; Servisler sekmesinden yeniden deneyin.", "en": "%@ could not be restarted and the old version may still be running. See the Console for the reason; try again from the Services tab."],
        "brewup.run.configRejected": ["tr": "%@ yeniden BAŞLATILMADI, eski sürüm çalışmaya devam ediyor: ayar dosyası yeni sürümün denetiminden geçmedi. Düzeltip Servisler sekmesinden yeniden başlatın: %@",
                                      "en": "%@ was NOT restarted and the old version keeps running: its configuration did not pass the new version's check. Fix it, then restart from the Services tab: %@"],
        "brewup.run.appRestarted": ["tr": "✅ %@ yeniden başlatıldı", "en": "✅ %@ was restarted"],
        "brewup.run.appSlow":      ["tr": "⚠️ %@ henüz yanıt vermiyor, Alan Adları sekmesinden denetleyin", "en": "⚠️ %@ is not answering yet, check it in the Domains tab"],
        "brewup.run.appElsewhere": ["tr": "⚠️ %@ BRAMPP'in dışında başlatılmış ve eski sürümle çalışıyor. Onu başlattığınız yerden yeniden başlatın.", "en": "⚠️ %@ was started outside BRAMPP and is still running the old version. Restart it where you started it."],
        "brewup.run.mariadbDown":  ["tr": "MariaDB yeni sürümle yanıt vermiyor. Yedek: %@", "en": "MariaDB is not answering with the new version. Backup: %@"],
        "brewup.run.tables":       ["tr": "Tablolar yeni sürüme uyarlanıyor (mariadb-upgrade)", "en": "Adapting the tables to the new version (mariadb-upgrade)"],
        "brewup.run.tablesFailed": ["tr": "mariadb-upgrade bitirilemedi (kod %d). MariaDB çalışıyor; servis satırındaki düğmeyle yeniden deneyin.", "en": "mariadb-upgrade did not finish (code %d). MariaDB is running; try again with the button on its row."],
        "brewup.run.missing":      ["tr": "Yeni sunucuda görünmeyen veritabanları: %@. Yedek: %@", "en": "Databases missing from the new server: %@. Backup: %@"],
        "brewup.run.done":         ["tr": "Tamamlandı", "en": "Done"],
        "brewup.run.doneWithProblems": ["tr": "Tamamlanamadı: ❌ ile işaretli satırlara bakın", "en": "Not completed: see the lines marked ❌"],
        "svc.portSettingsHelp": ["tr": "HTTP / HTTPS port ayarları", "en": "HTTP / HTTPS port settings"],
        "svc.uninstallHelp":  ["tr": "%@ ve kütüphane dosyalarını kaldır", "en": "Remove %@ and its library files"],
        "svc.apachePortNote": ["tr": "httpd.conf ve httpd-ssl.conf dosyaları güncellenir,\nApache otomatik olarak yeniden başlatılır.", "en": "httpd.conf and httpd-ssl.conf are updated,\nApache restarts automatically."],
        "svc.nginxPortNote":  ["tr": "servers/ dizinindeki tüm .conf dosyaları güncellenir,\nNginx otomatik olarak yeniden başlatılır.", "en": "All .conf files in the servers/ directory are updated,\nNginx restarts automatically."],
        "svc.defaultVal":     ["tr": "(varsayılan: %@)", "en": "(default: %@)"],
        "svc.awaitingResponse": ["tr": "Yanıt bekleniyor", "en": "Awaiting response"],
        "svc.autoConfirmIn":  ["tr": "· %d sn içinde otomatik 'y'", "en": "· auto 'y' in %ds"],
        "svc.send":           ["tr": "Gönder", "en": "Send"],
        "svc.no":             ["tr": "Hayır (n)", "en": "No (n)"],

        // DatabaseTabView
        "db.adminerDesc":     ["tr": "phpMyAdmin tarzı hafif arayüz — tek dosya, ~500 KB", "en": "phpMyAdmin-style lightweight UI — a single file, ~500 KB"],
        "db.adminerOpen":     ["tr": "Adminer Aç", "en": "Open Adminer"],
        "db.adminerOpenHelp": ["tr": "localhost/adminer adresini tarayıcıda açar", "en": "Opens localhost/adminer in the browser"],
        "db.adminerRemoveHelp": ["tr": "Adminer'i kaldır (dosya + Apache/Nginx yapılandırmaları)", "en": "Remove Adminer (file + Apache/Nginx configs)"],
        "db.adminerInstallHelp": ["tr": "Tek dosya indirilir; Apache + Nginx otomatik yapılandırılır", "en": "A single file is downloaded; Apache + Nginx are configured automatically"],
        "db.pgConfigHelp":    ["tr": "pg_hba.conf trust auth • postgres superuser • boş şifre • test DB", "en": "pg_hba.conf trust auth • postgres superuser • empty password • test DB"],
        "db.myCnfNote":       ["tr": "[mariadbd] bölümüne yazılır; kaydedince MariaDB yeniden başlar.", "en": "Written to the [mariadbd] section; MariaDB restarts on save."],
        // ── Redis istatistik paneli ──
        "db.redis.stats":     ["tr": "Canlı Durum",        "en": "Live Status"],
        "db.redis.uptime":    ["tr": "Çalışma süresi",     "en": "Uptime"],
        "db.redis.clients":   ["tr": "Bağlı istemci",      "en": "Connected clients"],
        "db.redis.memory":    ["tr": "Bellek kullanımı",   "en": "Memory used"],
        "db.redis.peak":      ["tr": "Zirve bellek",       "en": "Peak memory"],
        "db.redis.hitRate":   ["tr": "İsabet oranı",       "en": "Hit rate"],
        "db.redis.keys":      ["tr": "Toplam anahtar",     "en": "Total keys"],
        "db.redis.commands":  ["tr": "İşlenen komut",      "en": "Commands processed"],
        "db.redis.noData":    ["tr": "henüz istek yok",    "en": "no requests yet"],
        "db.redis.unlimited": ["tr": "sınırsız",           "en": "unlimited"],
        "db.redis.stopped":   ["tr": "Redis çalışmıyor — durum okunamıyor",
                               "en": "Redis is not running — status unavailable"],
        "db.redisNote":       ["tr": "redis.conf'a yazılır; kaydedince Redis yeniden başlar.", "en": "Written to redis.conf; Redis restarts on save."],

        // DomainsTabView
        "dom.startCmdDefault": ["tr": "Varsayılan: %@  ·  start.sh üzerinden çalıştırılır", "en": "Default: %@  ·  Runs via start.sh"],
        "dom.defaultVal":     ["tr": "Varsayılan: %@", "en": "Default: %@"],
        "dom.mkcertMissing":  ["tr": "mkcert CA kurulu değil", "en": "mkcert CA not installed"],
        "dom.loadedOkPlain":  ["tr": "%@ başarıyla yüklendi.", "en": "%@ loaded successfully."],

        // PHPExtensionsTabView
        "ext.gearHelp":       ["tr": "%@ yapılandırma dosyasını (ext-%@.ini) editörde aç", "en": "Open the %@ configuration file (ext-%@.ini) in the editor"],
        // ── Sekmeler ──
        "tab.domains":       ["tr": "Alan Adları", "en": "Domains"],
        "tab.services":      ["tr": "Servisler",   "en": "Services"],
        "tab.database":      ["tr": "Veritabanı",  "en": "Database"],
        "tab.phpExt":        ["tr": "PHP Ext.",    "en": "PHP Ext."],
        "tab.logs":          ["tr": "Loglar",      "en": "Logs"],

        // ── Ortak ──
        "common.help":       ["tr": "Yardım",      "en": "Help"],
        "common.close":      ["tr": "Kapat",       "en": "Close"],
        "common.settings":   ["tr": "Ayarlar",     "en": "Settings"],
        "common.installing": ["tr": "Kuruluyor...", "en": "Installing..."],
        "common.loading":    ["tr": "Okunuyor...",  "en": "Loading..."],
        "common.done":       ["tr": "Tamamlandı",  "en": "Done"],
        "common.brewMissing.title": ["tr": "Homebrew Kurulu Değil", "en": "Homebrew Not Installed"],
        "common.brewMissing.msg":   ["tr": "Servisleri yönetmek için Homebrew gerekiyor. Kurulum sihirbazından kurabilirsiniz.", "en": "Homebrew is required to manage services. You can install it from the setup wizard."],
        "mkcert.installing.title": ["tr": "mkcert Kuruluyor", "en": "Installing mkcert"],
        "mkcert.ca.title":         ["tr": "mkcert CA Kurulumu", "en": "mkcert CA Installation"],

        // ── Dil ayarı ──
        "settings.language.header":  ["tr": "Dil",  "en": "Language"],
        "settings.language.label":   ["tr": "Uygulama dili:", "en": "App language:"],
        "settings.language.note":    ["tr": "Türkçe dışındaki sistem dilleri İngilizce olarak gösterilir.",
                                      "en": "System languages other than Turkish are shown in English."],

        // ── Yardım içeriği ──
        "help.title":        ["tr": "Yardım ve Rehber", "en": "Help & Guide"],
        "help.intro":        ["tr": "BRAMPP, Homebrew tabanlı yerel geliştirme ortamınızı yönetir: web sunucuları, veritabanları ve domainler.",
                              "en": "BRAMPP manages your Homebrew-based local development environment: web servers, databases and domains."],

        "help.services.title": ["tr": "Servisler", "en": "Services"],
        "help.services.body":  ["tr": "Servisler sekmesinden Apache, Nginx, PHP, MariaDB, PostgreSQL, Redis gibi servisleri kurabilir, başlatabilir ve durdurabilirsiniz. Servisler `brew services run` ile başlatılır (oturum boyunca; girişte otomatik başlamaz).",
                                "en": "From the Services tab you can install, start and stop services like Apache, Nginx, PHP, MariaDB, PostgreSQL, Redis. Services are started with `brew services run` (for the session only; they do not auto-start at login)."],

        "help.domains.title": ["tr": "Alan Adları", "en": "Domains"],
        "help.domains.body":  ["tr": "Yeni Alan Adı ile PHP, Node.js, Python, .NET veya statik site ekleyin. mkcert ile otomatik HTTPS, /etc/hosts girişi ve vhost oluşturulur. Sağ tık menüsünden: Yeniden Adlandır, Devre Dışı Bırak, Bağlantıyı Test Et. Alt alan adları (demo.magaza.test) ana alan adının altında gruplanır.",
                              "en": "Add PHP, Node.js, Python, .NET or static sites with New Domain. Automatic HTTPS (mkcert), /etc/hosts entry and vhost are created. Right-click menu: Rename, Disable, Test Connection. Subdomains (demo.shop.test) are grouped under their main domain."],

        "help.database.title": ["tr": "Veritabanı", "en": "Database"],
        "help.database.body":  ["tr": "MariaDB, PostgreSQL ve Redis'i yönetin. Veritabanı oluştur/sil, .sql yedek al / geri yükle. Web arayüzü için phpMyAdmin veya Adminer (tek dosya, hem MySQL hem PostgreSQL) kurabilirsiniz; ikisi de yalnızca bu Mac'in tarayıcısından açılır. redis.conf / my.cnf / postgresql.conf ayar panelleri mevcuttur.",
                              "en": "Manage MariaDB, PostgreSQL and Redis. Create/drop databases, back up/restore .sql dumps. For a web UI install phpMyAdmin or Adminer (single file, both MySQL and PostgreSQL); both open only in this Mac's browser. Config panels for redis.conf / my.cnf / postgresql.conf are available."],

        "help.hosts.title": ["tr": "/etc/hosts satırları", "en": "/etc/hosts entries"],
        "help.hosts.body":  ["tr": "Her alan adı /etc/hosts'a iki satır alır: 127.0.0.1 ve ::1 (yönetici şifresi gerekir). Satırlar sonradan silinirse alan adı tarayıcıda açılmaz; Servisler → Teşhis hangilerinin eksik olduğunu gösterir. Eklemek için alan adını devre dışı bırakıp yeniden etkinleştirin: eksik satırların hepsi birlikte yazılır. Bu, alan adının vhost dosyasını yeniden üretir, çalışan uygulamasını ve açık paylaşımını durdurur; dosyayı elle düzenlediyseniz satırları /etc/hosts'a kendiniz ekleyin.",
                             "en": "Every domain gets two lines in /etc/hosts: 127.0.0.1 and ::1 (requires the admin password). If the lines are removed later, the domain no longer opens in the browser; Services → Diagnostics shows which ones are missing. To add them, disable the domain and enable it again: all missing lines are written together. This regenerates the domain's vhost file and stops its running app and open share; if you edited that file by hand, add the lines to /etc/hosts yourself."],

        "help.tips.title": ["tr": "İpuçları", "en": "Tips"],
        "help.tips.body":  ["tr": "• Menü çubuğu simgesinden servisleri hızlıca yönetin.\n• Ayarlar → Görüntülü: menü simgesini gizleyebilir, pencere kapatma davranışını seçebilirsiniz.\n• Ayarlar → Güncellemeler: yönetilen paketler için `brew outdated` denetimi.\n• Sorun mu var? Loglar sekmesine ve Ayarlar → Konsol seçeneklerine bakın.",
                            "en": "• Manage services quickly from the menu bar icon.\n• Settings → Appearance: hide the menu icon, choose the window-close behavior.\n• Settings → Updates: `brew outdated` check for managed packages.\n• Having issues? See the Logs tab."],

        // ── Ayarlar: sekmeler ──
        "set.tab.general":  ["tr": "Genel",     "en": "General"],
        "set.tab.services": ["tr": "Servisler", "en": "Services"],
        "set.tab.console":  ["tr": "Konsol",    "en": "Console"],
        "set.tab.ssl":      ["tr": "SSL",       "en": "SSL"],
        "set.tab.mcp":      ["tr": "MCP",       "en": "MCP"],
        "set.tab.advanced": ["tr": "Gelişmiş",  "en": "Advanced"],
        "set.mcp.openBrowser":     ["tr": "Tarayıcıda Aç", "en": "Open in Browser"],
        "set.mcp.openBrowserHelp": ["tr": "Kurulum yönergelerini tarayıcıda açar (Claude Code, Claude Desktop ve beceri dosyası)", "en": "Opens the setup instructions in your browser (Claude Code, Claude Desktop and the skill file)"],
        "set.mcp.intro":           ["tr": "BRAMPP'i Claude gibi yapay zekâ araçlarına bağlar. Araçlar canlı yöneticiler üzerinden çalışır — yapılan her değişiklik arayüze anında yansır.", "en": "Connects BRAMPP to AI tools like Claude. Tools run through the live managers — every change is reflected in the UI instantly."],
        "set.mcp.toolsTitle":      ["tr": "Kullanılabilir Araçlar", "en": "Available Tools"],
        "set.mcp.security":        ["tr": "Sunucu yalnızca 127.0.0.1 adresine bağlanır, ağdan erişilemez. Tarayıcı kaynaklı isteklerde Origin ve Host doğrulanır.", "en": "The server binds to 127.0.0.1 only and is not reachable from the network. Browser-originated requests are validated by Origin and Host."],
        "set.mcp.claudeSection":   ["tr": "Claude Entegrasyonu", "en": "Claude Integration"],
        "set.mcp.desktopTitle":    ["tr": "Claude Desktop", "en": "Claude Desktop"],
        "set.mcp.desktopAdd":      ["tr": "Yapılandırmaya Ekle", "en": "Add to Config"],
        "set.mcp.desktopRemove":   ["tr": "Yapılandırmadan Kaldır", "en": "Remove from Config"],
        "set.mcp.desktopOn":       ["tr": "Claude Desktop yapılandırmasında kayıtlı", "en": "Registered in the Claude Desktop config"],
        "set.mcp.desktopOff":      ["tr": "Claude Desktop yapılandırmasında kayıtlı değil", "en": "Not registered in the Claude Desktop config"],
        "set.mcp.desktopMissing":  ["tr": "Claude Desktop yapılandırma dosyası bulunamadı", "en": "Claude Desktop configuration file not found"],
        "set.mcp.desktopNote":     ["tr": "Claude Desktop yalnızca komut (stdio) tipi sunucu kabul ettiğinden mcp-remote köprüsü yazılır; Node.js gerekir.", "en": "Claude Desktop only accepts command (stdio) servers, so an mcp-remote bridge entry is written; requires Node.js."],
        "set.mcp.skillTitle":      ["tr": "Claude Becerisi (Skill)", "en": "Claude Skill"],
        "set.mcp.skillAdd":        ["tr": "Beceriyi Kur", "en": "Install Skill"],
        "set.mcp.skillRemove":     ["tr": "Beceriyi Kaldır", "en": "Remove Skill"],
        "set.mcp.skillOn":         ["tr": "~/.claude/skills içinde kurulu", "en": "Installed in ~/.claude/skills"],
        "set.mcp.skillOff":        ["tr": "Kurulu değil", "en": "Not installed"],
        "set.mcp.skillNote":       ["tr": "Beceri dosyası Claude'a araçları ne zaman ve nasıl kullanacağını anlatır — araç listesi, argümanlar ve örnekler.", "en": "The skill file tells Claude when and how to use the tools — tool list, arguments and examples."],
        "set.mcp.backupNote":      ["tr": "Değişiklikten önce mevcut yapılandırma zaman damgalı olarak yedeklenir.", "en": "The existing configuration is backed up with a timestamp before any change."],
        "set.mcp.backupDone":      ["tr": "Yedek alındı: %@", "en": "Backup created: %@"],
        "set.mcp.restartNote":     ["tr": "Değişiklik Claude Desktop yeniden başlatıldığında etkinleşir.", "en": "The change takes effect after restarting Claude Desktop."],
        "set.mcp.writeFailed":     ["tr": "İşlem başarısız: %@", "en": "Operation failed: %@"],
        "set.mcp.revealBackup":    ["tr": "Yedeği Göster", "en": "Reveal Backup"],
        "set.mcp.permissions":     ["tr": "Erişim İzinleri", "en": "Access Permissions"],
        "set.mcp.permNote":        ["tr": "Yapay zekâ istemcisi yalnızca izin verdiğiniz araçları görür ve çağırabilir. Kapalı alanların araçları listede hiç görünmez.", "en": "The AI client only sees and can call the tools you allow. Tools of disabled areas never appear in the list."],
        "set.mcp.reconnectNote":   ["tr": "Bu liste BRAMPP'ın sunduğu araçları gösterir. Bağlı bir istemci listeyi yalnızca BAĞLANIRKEN alır: bir izni yeni değiştirdiyseniz, yeni araçlar istemci yeniden bağlanana kadar orada görünmez.", "en": "This list is what BRAMPP offers. A connected client fetches the list only WHEN IT CONNECTS: if you just changed a permission, the new tools stay invisible there until the client reconnects."],
        "set.mcp.perm.none":       ["tr": "İzin yok", "en": "No access"],
        "set.mcp.perm.read":       ["tr": "Okuma", "en": "Read"],
        "set.mcp.perm.write":      ["tr": "Okuma + Yazma", "en": "Read + Write"],
        "set.mcp.scope.domains":   ["tr": "Alan Adları", "en": "Domains"],
        "set.mcp.scope.services":  ["tr": "Servisler", "en": "Services"],
        "set.mcp.scope.databases": ["tr": "Veritabanları", "en": "Databases"],
        "set.mcp.scope.logs":      ["tr": "Loglar", "en": "Logs"],
        "set.mcp.scope.sharing":   ["tr": "Paylaşım", "en": "Sharing"],
        "set.mcp.scope.domainsDesc":   ["tr": "Listeleme, oluşturma, güncelleme, etkinleştirme, uygulama başlat/durdur", "en": "List, create, update, enable/disable, start/stop apps"],
        "set.mcp.scope.servicesDesc":  ["tr": "Durum sorgulama, başlatma, durdurma, yeniden başlatma", "en": "Status, start, stop, restart"],
        "set.mcp.scope.databasesDesc": ["tr": "Listeleme, oluşturma, sorgulama (yazma sorguları yalnızca Yazma izniyle)", "en": "List, create, query (write queries require Read + Write)"],
        "set.mcp.scope.logsDesc":      ["tr": "BRAMPP konsolu ve alan adı logları (hata/erişim/uygulama)", "en": "BRAMPP console and domain logs (error/access/app)"],
        "set.mcp.scope.sharingDesc":   ["tr": "Cloudflare tüneli açma/kapatma — siteyi HERKESE AÇIK bir adrese çıkarır", "en": "Open and close a Cloudflare tunnel — puts the site on a PUBLIC address"],
        "set.mcp.activeTools":     ["tr": "%d araç etkin", "en": "%d tools enabled"],
        "set.mcp.codexOn":         ["tr": "~/.codex/config.toml içinde kayıtlı", "en": "Registered in ~/.codex/config.toml"],
        "set.mcp.codexOff":        ["tr": "~/.codex/config.toml içinde kayıtlı değil", "en": "Not registered in ~/.codex/config.toml"],
        "set.mcp.codexMissing":    ["tr": "ChatGPT Codex yapılandırma klasörü (~/.codex) bulunamadı", "en": "The ChatGPT Codex configuration folder (~/.codex) was not found"],
        "set.mcp.portMismatch":    ["tr": "Yazılı port geçerli porttan farklı: %@ ≠ %@", "en": "The written port differs from the current one: %@ ≠ %@"],
        "set.mcp.portMismatchFix": ["tr": "Şu istemcilerin yapılandırması eski porta bakıyor: %@ — yeni adres: %@", "en": "These clients still point at the old port: %@ — new address: %@"],
        "set.mcp.portSynced":      ["tr": "Yapılandırma yeni portla güncellendi: %@ → %@", "en": "Configuration updated with the new port: %@ → %@"],

        // ── Ayarlar: sıfırlama ──
        "set.reset.title":   ["tr": "Ayarları Sıfırla",  "en": "Reset Settings"],
        "set.reset.confirm": ["tr": "Tüm ayarlar varsayılana döner ve kurulum sihirbazı yeniden gösterilir.",
                              "en": "All settings return to defaults and the setup wizard is shown again."],
        "set.reset.all":     ["tr": "Tüm ayarları sıfırla", "en": "Reset all settings"],
        "set.reset.button":  ["tr": "Sıfırla", "en": "Reset"],
        "common.cancel":     ["tr": "İptal",   "en": "Cancel"],
        "common.open":       ["tr": "Aç",      "en": "Open"],
        "common.apply":      ["tr": "Uygula",  "en": "Apply"],
        "common.default":    ["tr": "Varsayılan", "en": "Default"],
        "common.change":     ["tr": "Değiştir…", "en": "Change…"],
        "common.openFinder": ["tr": "Finder'da Aç", "en": "Reveal in Finder"],
        "common.seconds":    ["tr": "sn", "en": "s"],

        // ── Ayarlar: Genel ──
        "set.php.header":       ["tr": "PHP", "en": "PHP"],
        "set.php.default":      ["tr": "Varsayılan PHP sürümü:", "en": "Default PHP version:"],
        "set.refresh.header":   ["tr": "Otomatik Yenileme", "en": "Auto Refresh"],
        "set.refresh.interval": ["tr": "Durum yenileme aralığı:", "en": "Status refresh interval:"],
        "set.refresh.note":     ["tr": "En az 10, en fazla 300 saniye. Değişiklik anında uygulanır.",
                                 "en": "Between 10 and 300 seconds. Applied immediately."],
        "set.appearance.header":   ["tr": "Görünüm ve Davranış", "en": "Appearance & Behavior"],
        "set.menuIcon":            ["tr": "Menü çubuğu ikonunu göster", "en": "Show menu bar icon"],
        "set.hideOnClose":         ["tr": "Pencere kapatınca gizle (çıkma)", "en": "Hide on window close (don't quit)"],
        "set.appearance.note":     ["tr": "Gizleme kapalıyken kırmızı X uygulamadan tamamen çıkar; \"Kapanırken servisleri durdur\" ayarına uyulur.",
                                    "en": "When hiding is off, the red X fully quits the app; the \"Stop services on quit\" setting is honored."],
        "set.site.header":         ["tr": "Site Konumu", "en": "Site Location"],
        "set.site.newFolder":      ["tr": "Yeni domain klasörü:", "en": "New domain folder:"],
        "set.site.note":           ["tr": "Yalnızca YENİ oluşturulan domainler bu klasöre gider; mevcut domainlerin yolu değişmez.",
                                    "en": "Only NEWLY created domains go to this folder; existing domains keep their path."],
        "set.dirs.header":         ["tr": "Dizinler ve Dosyalar", "en": "Directories & Files"],
        "set.dirs.note":           ["tr": "Klasörler Finder'da, yapılandırma dosyaları varsayılan metin editöründe açılır.",
                                    "en": "Folders open in Finder, config files open in your default text editor."],

        // ── Ayarlar: Servisler ──
        "set.svcBehavior.header":  ["tr": "Servis Davranışı", "en": "Service Behavior"],
        "set.autoStart":           ["tr": "Uygulama açılışında servisleri başlat", "en": "Start services at app launch"],
        "set.autoStop":            ["tr": "Uygulama kapanırken servisleri durdur", "en": "Stop services on quit"],
        "set.notify":              ["tr": "Servis çöküşlerinde bildirim gönder", "en": "Notify on service crashes"],
        "set.svcBehavior.note":    ["tr": "\"Son çalışan servisleri başlat\": uygulama kapanırken çalışır durumda olan servisler bir sonraki açılışta otomatik başlatılır.",
                                    "en": "\"Start last running services\": services running at quit are auto-started on next launch."],
        "set.dep.header":          ["tr": "Bağımlı Servisler", "en": "Dependent Services"],
        "set.dep.startPHP":        ["tr": "Web sunucusu başladığında PHP-FPM'i başlat", "en": "Start PHP-FPM when web server starts"],
        "set.dep.stopPHP":         ["tr": "Web sunucusu durduğunda PHP-FPM'i durdur", "en": "Stop PHP-FPM when web server stops"],
        "set.dep.stopDomains":     ["tr": "Web sunucusu durduğunda domain servislerini durdur", "en": "Stop domain services when web server stops"],
        "set.confirm.header":      ["tr": "Kurulum Onayı", "en": "Install Confirmation"],
        "set.confirm.auto":        ["tr": "Kurulum onayına otomatik 'y' gönder", "en": "Auto-send 'y' to install prompts"],
        "set.confirm.wait":        ["tr": "Bekleme süresi:", "en": "Wait time:"],

        // ── Ayarlar: Konsol ──
        "set.view.header":         ["tr": "Görünüm", "en": "View"],
        "set.showConsole":         ["tr": "Konsol panelini göster", "en": "Show console panel"],
        "set.showConsole.note":    ["tr": "Kapatıldığında konsol bölmesi gizlenir, kayıt devam eder.",
                                    "en": "When off, the console pane is hidden; logging continues."],
        "set.svcCmd.header":       ["tr": "Servis Komutları", "en": "Service Commands"],
        "set.showCmd":             ["tr": "Servis komutlarını göster", "en": "Show service commands"],
        "set.showBrewOut":         ["tr": "Brew yanıt çıktısını göster", "en": "Show brew response output"],
        "set.svcCmd.note1":        ["tr": "Komut: başlat/durdur/yeniden başlat sırasında çalıştırılan brew satırı",
                                    "en": "Command: the brew line run during start/stop/restart"],
        "set.svcCmd.note2":        ["tr": "Yanıt: brew'in döndürdüğü stdout/stderr çıktısı",
                                    "en": "Response: the stdout/stderr returned by brew"],
        "set.verbose.header":      ["tr": "Gelişmiş Kayıt", "en": "Verbose Logging"],
        "set.verbose.toggle":      ["tr": "Tüm komutları kaydet (verbose)", "en": "Log all commands (verbose)"],
        "set.verbose.note":        ["tr": "Açıkken yenileme, port kontrolü, launchctl sorguları dahil her shell komutu konsola yazılır. Hata ayıklama için kullanın — normal kullanımda kapalı bırakın.",
                                    "en": "When on, every shell command (refresh, port checks, launchctl queries) is logged. Use for debugging — keep off in normal use."],

        // ── Ayarlar: Gelişmiş ──
        "set.system.header":       ["tr": "Sistem", "en": "System"],
        "set.brew.location":       ["tr": "Homebrew konumu:", "en": "Homebrew location:"],
        "set.brew.status":         ["tr": "Homebrew durumu:", "en": "Homebrew status:"],
        "set.brew.installed":      ["tr": "Kurulu", "en": "Installed"],
        "set.brew.notInstalled":   ["tr": "Kurulu değil", "en": "Not installed"],
        "set.wizard.label":        ["tr": "Kurulum sihirbazı:", "en": "Setup wizard:"],
        "set.wizard.done":         ["tr": "Tamamlandı", "en": "Completed"],
        "set.wizard.notDone":      ["tr": "Tamamlanmadı", "en": "Not completed"],
        "set.about.header":        ["tr": "Hakkında", "en": "About"],
        "set.about.version":       ["tr": "Versiyon:", "en": "Version:"],
        // ── Güncelleme denetimi ──
        "set.update.check":     ["tr": "Güncellemeleri denetle", "en": "Check for updates"],
        "set.update.checking":  ["tr": "Denetleniyor…",          "en": "Checking…"],
        "set.update.upToDate":  ["tr": "En güncel sürümdesiniz", "en": "You're up to date"],
        // %@ = yeni sürüm numarası
        "set.update.available": ["tr": "Yeni sürüm var: %@",     "en": "Update available: %@"],
        "set.update.failed":    ["tr": "Denetlenemedi — bağlantıyı kontrol edin",
                                 "en": "Couldn't check — verify your connection"],
        // ── Güncelleme bildirimi (Views/UpdatePromptView.swift) ──
        "upd.title":            ["tr": "Yeni sürüm hazır", "en": "A new version is ready"],
        // %@1 = kurulu sürüm, %@2 = yeni sürüm
        "upd.subtitle":         ["tr": "%@ sürümündesiniz — %@ yayınlandı",
                                 "en": "You're on %@ — %@ has been released"],
        "upd.notes.header":     ["tr": "Bu sürümde neler var", "en": "What's in this release"],
        "upd.notes.none":       ["tr": "Bu sürüm için not yayınlanmadı.",
                                 "en": "No release notes were published for this version."],
        "upd.notes.truncated":  ["tr": "Notlar kısaltıldı — tamamı sürüm sayfasında.",
                                 "en": "The notes were shortened — the full text is on the release page."],
        "upd.action.install":   ["tr": "İndir ve doğrula", "en": "Download and verify"],
        "upd.action.openPage":  ["tr": "Sürüm sayfasını aç", "en": "Open the release page"],
        "upd.check.title":            ["tr": "Güncellemeler denetleniyor", "en": "Checking for updates"],
        "upd.check.detail":           ["tr": "Yeni bir sürüm var mı diye bakılıyor. Birkaç saniye sürebilir.", "en": "Looking for a newer version. This can take a few seconds."],
        "upd.check.upToDate.title":   ["tr": "BRAMPP güncel", "en": "BRAMPP is up to date"],
        "upd.check.upToDate.detail":  ["tr": "Kurulu sürüm %@ ve yayınlanmış daha yenisi yok.", "en": "You are on %@ and there is nothing newer published."],
        "upd.check.failed.title":     ["tr": "Denetim yapılamadı", "en": "The check could not run"],
        "upd.check.failed.detail":    ["tr": "Sürüm bilgisine ulaşılamadı. İnternet bağlantınızı denetleyip yeniden deneyin.", "en": "The version information could not be reached. Check your connection and try again."],
        "upd.action.installNow":     ["tr": "Güncelle ve yeniden başlat", "en": "Update and restart"],
        "upd.action.installingNow":  ["tr": "Hazırlanıyor…", "en": "Preparing…"],
        "upd.selfFail.blocked":   ["tr": "Bu kurulum yerinde güncellenemiyor (uygulamanın bulunduğu klasöre yazılamıyor). Kalıbı açıp BRAMPP'ı Uygulamalar'a sürükleyin.", "en": "This copy cannot be updated in place — the folder holding the app is not writable. Open the image and drag BRAMPP to Applications."],
        "upd.selfFail.mount":     ["tr": "Disk kalıbı bağlanamadı. Kalıbı elle açıp sürükleyebilirsiniz.", "en": "The disk image could not be mounted. You can open it and drag manually."],
        "upd.selfFail.missing":   ["tr": "Kalıbın içinde BRAMPP.app bulunamadı — indirme bozuk olabilir. Yeniden indirmeyi deneyin.", "en": "BRAMPP.app was not found inside the image — the download may be damaged. Try downloading again."],
        "upd.selfFail.copy":      ["tr": "Yeni sürüm kopyalanamadı; kurulu sürüm olduğu gibi duruyor. Kalıbı açıp elle sürükleyebilirsiniz.", "en": "The new version could not be copied; your installed version is untouched. You can open the image and drag manually."],
        "upd.selfFail.signature": ["tr": "İndirilen dosya denetimden geçmedi — kurulum YAPILMADI. Yeniden indirmeyi deneyin.", "en": "The download did not pass the check — nothing was installed. Try downloading again."],
        "upd.selfFail.team":      ["tr": "İndirilen dosya BRAMPP'ın yayıncısından gelmiyor — kurulum yapılmadı. İndirmeyi kendiniz başlatmadıysanız bu bağlantıya güvenmeyin.", "en": "The download did not come from BRAMPP's publisher — nothing was installed. If you did not start this download yourself, do not trust it."],
        "upd.selfFail.notary":    ["tr": "İndirilen dosya doğrulanamadı — kurulum yapılmadı. İnternet bağlantınız yoksa daha sonra deneyin.", "en": "The download could not be verified — nothing was installed. If you are offline, try again later."],
        "upd.selfFail.script":    ["tr": "Güncelleme hazırlığı yazılamadı; kurulu sürüm olduğu gibi duruyor.", "en": "The update step could not be written; your installed version is untouched."],
        "upd.action.skip":      ["tr": "Bu sürümü atla", "en": "Skip this version"],
        "upd.action.later":     ["tr": "Sonra hatırlat", "en": "Remind me later"],
        "upd.later.1day":       ["tr": "Yarın", "en": "Tomorrow"],
        "upd.later.3days":      ["tr": "3 gün sonra", "en": "In 3 days"],
        "upd.later.1week":      ["tr": "1 hafta sonra", "en": "In a week"],
        "upd.mandatory":        ["tr": "Bu güncelleme zorunlu olarak işaretlendi.",
                                 "en": "This update is marked mandatory."],
        "upd.blocked":          ["tr": "Kullandığınız sürüm sorunlu olarak işaretlendi — güncellemeniz önerilir.",
                                 "en": "The version you are running was flagged as faulty — updating is strongly recommended."],
        // %@ = manifestteki minimumOS. Sürüm GERÇEKTEN var; eksik olan bu makinenin
        // macOS'u — bu yüzden "güncelsiniz" denmez, indirme de sunulmaz.
        "upd.needsNewerOS":     ["tr": "Bu sürüm macOS %@ ya da üstünü gerektiriyor — önce macOS'unuzu yükseltin.",
                                 "en": "This release requires macOS %@ or newer — update macOS first."],
        // %@ = kanal adı
        "upd.channelBadge":     ["tr": "%@ kanalı", "en": "%@ channel"],
        // %@ = yayın tarihi
        "upd.published":        ["tr": "Yayın tarihi: %@", "en": "Published: %@"],

        // ── Güncelleme: indirme ve doğrulama ──
        // %@ = yüzde
        "upd.dl.downloading":   ["tr": "İndiriliyor… %@", "en": "Downloading… %@"],
        "upd.dl.verifying":     ["tr": "İndirilen dosya denetleniyor…",
                                 "en": "Checking the signature and notarization…"],
        "upd.dl.ready":         ["tr": "Doğrulandı. Kurmak için açılan pencerede BRAMPP'i Uygulamalar klasörüne sürükleyin.",
                                 "en": "Verified. To install, drag BRAMPP into your Applications folder in the window that opens."],
        "upd.dl.reveal":        ["tr": "Doğrulanmış disk kalıbını aç", "en": "Open the verified disk image"],
        "upd.dl.cancel":        ["tr": "İndirmeyi durdur", "en": "Stop the download"],
        "upd.dl.discard":       ["tr": "İndirileni sil", "en": "Delete the download"],
        "upd.dl.noHash":        ["tr": "Bu denetim doğrulanabilir bir sağlama içermiyor — indirme uygulama içinde yapılmaz. Sürüm sayfasından indirin.",
                                 "en": "This check carried no verifiable checksum — BRAMPP will not download it for you. Get it from the release page."],
        // %@ = upd.fail.* neden parçası
        "upd.dl.failed":        ["tr": "Doğrulama başarısız: %@ — indirilen dosya silindi.",
                                 "en": "Verification failed: %@ — the download was deleted."],

        // ── Güncelleme: doğrulama başarısızlık NEDENLERİ ──
        // Tek başına cümle DEĞİL: `upd.dl.failed` kalıbının içine yerleşirler.
        "upd.fail.url":         ["tr": "indirme adresi beklenen yayın adresi değil",
                                 "en": "the download address is not the expected release address"],
        "upd.fail.http":        ["tr": "indirme tamamlanamadı", "en": "the download did not complete"],
        "upd.fail.sha":         ["tr": "dosya sağlaması yayınlanan değerle eşleşmiyor",
                                 "en": "the file's checksum does not match the published one"],
        "upd.fail.mount":       ["tr": "disk kalıbı açılamadı", "en": "the disk image could not be opened"],
        "upd.fail.noApp":       ["tr": "disk kalıbında BRAMPP.app bulunamadı",
                                 "en": "BRAMPP.app was not found in the disk image"],
        "upd.fail.codesign":    ["tr": "indirilen dosya bozuk ya da değiştirilmiş",
                                 "en": "the signature did not verify (codesign)"],
        "upd.fail.team":        ["tr": "bu dosya BRAMPP'ın yayıncısından gelmiyor",
                                 "en": "the developer Team ID does not match this app's"],
        "upd.fail.gatekeeper":  ["tr": "indirilen dosya doğrulanamadı",
                                 "en": "Apple notarization did not verify (Gatekeeper)"],
        "upd.fail.selfUnsigned":["tr": "bu kopya Developer ID ile imzalanmamış (geliştirme derlemesi) — karşılaştırılacak kimlik yok",
                                 "en": "this copy is not Developer ID signed (a development build) — there is no identity to compare against"],
        // EŞLEŞMEYEN değil, OLMAYAN sağlama. Ayrı bir neden: `upd.fail.sha` kalıbı
        // "indirilen dosya silindi" der ve burada indirilmiş bir dosya yoktur.
        "upd.fail.noHash":      ["tr": "bu sürüm için yayınlanmış bir sağlama yok — doğrulanamayacak dosya indirilmez",
                                 "en": "no checksum was published for this release — a file that cannot be verified is not downloaded"],

        // ── Ayarlar: Güncelleme sekmesi (Views/UpdatesSettingsView.swift) ──
        "set.tab.updates":          ["tr": "Güncelleme", "en": "Updates"],
        "set.upd.version.header":   ["tr": "Bu sürüm", "en": "This version"],
        "set.upd.installed":        ["tr": "Kurulu sürüm", "en": "Installed version"],
        // %@ = tarih
        "set.upd.lastCheck":        ["tr": "Son denetim: %@", "en": "Last checked: %@"],
        "set.upd.lastCheckNever":   ["tr": "Henüz denetlenmedi", "en": "Not checked yet"],
        "set.upd.checkNow":         ["tr": "Şimdi denetle", "en": "Check now"],
        // Daha yeni sürüm YOK ama kurulu sürüm sorunlu işaretli — "en güncel
        // sürümdesiniz" yeşil onayının yerine geçer.
        "set.upd.blockedCurrent":   ["tr": "Kullandığınız sürüm sorunlu olarak işaretlendi",
                                     "en": "The version you are running was flagged as faulty"],
        "set.upd.details":          ["tr": "Ayrıntıları göster", "en": "Show the details"],
        "set.upd.channel.header":   ["tr": "Kanal", "en": "Channel"],
        "set.upd.channel.label":    ["tr": "Güncelleme kanalı", "en": "Update channel"],
        "set.upd.channel.stable":   ["tr": "Kararlı", "en": "Stable"],
        "set.upd.channel.beta":     ["tr": "Beta", "en": "Beta"],
        "set.upd.channel.nightly":  ["tr": "Gecelik", "en": "Nightly"],
        // %@ = kanal adı
        "set.upd.channel.reserved": ["tr": "%@ kanalında henüz yayın yok — denetim kararlı kanala düşer.",
                                     "en": "Nothing is published on the %@ channel yet — checks fall back to stable."],
        "set.upd.channel.note":     ["tr": "Kanal, sürüm bilgisinin okunduğu adresi seçer. Yayınlanan dosyalar GitHub Releases'te kalır.",
                                     "en": "The channel picks which address the version information is read from. The released files stay on GitHub Releases."],
        "set.upd.auto.header":      ["tr": "Otomatik denetim", "en": "Automatic checking"],
        "set.upd.auto.toggle":      ["tr": "Her açılışta denetle", "en": "Check on every launch"],
        "set.upd.auto.note":        ["tr": "Denetim küçük bir JSON dosyasını ve sürüm notlarını okur. Makineniz hakkında sürüm numarasından başka bir şey gönderilmez.",
                                     "en": "A check reads a small JSON file and the release notes. Nothing about your machine is sent beyond the version number."],
        "set.upd.dl.header":        ["tr": "İndirme", "en": "Downloading"],
        "set.upd.dl.auto":          ["tr": "Yeni sürüm bulununca arka planda indir",
                                     "en": "Download in the background when one is found"],
        // "İndirdikten sonra" DEĞİL: bu ayar indirmenin ARDINDAN ne olacağını değil,
        // bildirim penceresinin ana düğmesinin NE SUNACAĞINI seçer — `notify` iken
        // düğme yalnızca sürüm sayfasını açar, indirme hiç önerilmez.
        "set.upd.dl.mode":          ["tr": "Yeni sürüm bulununca", "en": "When a new version is found"],
        "set.upd.dl.mode.notify":   ["tr": "Yalnızca haber ver", "en": "Only tell me"],
        "set.upd.dl.mode.download": ["tr": "İndir ve doğrula, kurulumu bana bırak",
                                     "en": "Download and verify, leave the install to me"],
        "set.upd.dl.mode.open":     ["tr": "İndir, doğrula ve kurulum penceresini aç",
                                     "en": "Download, verify and open the install window"],
        "set.upd.dl.note":          ["tr": "Yukarıdaki kutu işaretli DEĞİLSE hiçbir şey kendiliğinden inmez; indirme ancak bildirim penceresindeki düğmeye basınca başlar. BRAMPP kendini KENDİLİĞİNDEN değiştirmez: doğrulanan disk kalıbı açılır, uygulamayı Uygulamalar klasörüne siz sürüklersiniz.",
                                     "en": "Unless the box above is ticked, nothing is downloaded on its own — a download starts only when you press the button in the update window. And BRAMPP never replaces itself: the verified disk image is opened and you drag the app into Applications yourself."],
        "set.upd.state.header":     ["tr": "Atlanan ve ertelenen", "en": "Skipped and snoozed"],
        // %@ = sürüm
        "set.upd.state.skipped":    ["tr": "%@ sürümü atlandı", "en": "Version %@ is skipped"],
        // %@ = tarih
        "set.upd.state.snoozed":    ["tr": "%@ tarihine kadar ertelendi", "en": "Snoozed until %@"],
        "set.upd.state.none":       ["tr": "Atlanan sürüm ya da erteleme yok.", "en": "Nothing is skipped or snoozed."],
        "set.upd.state.clear":      ["tr": "Temizle", "en": "Clear"],
        "set.upd.safety.header":    ["tr": "Kurulmadan önce denetlenenler", "en": "Checked before anything is installed"],
        "set.upd.safety.https":     ["tr": "İndirme, beklenen yayın adresinden ve https ile yapılır",
                                     "en": "The download comes over https from the expected release address"],
        "set.upd.safety.sha":       ["tr": "Dosya sağlaması yayınlanan sha256 ile karşılaştırılır",
                                     "en": "The file's checksum is compared against the published sha256"],
        "set.upd.safety.codesign":  ["tr": "İmza bütünlüğü denetlenir (codesign --verify --deep --strict)",
                                     "en": "Signature integrity is checked (codesign --verify --deep --strict)"],
        "set.upd.safety.gatekeeper":["tr": "Apple noter onayı denetlenir (spctl --assess --type execute)",
                                     "en": "Apple notarization is checked (spctl --assess --type execute)"],
        "set.upd.safety.team":      ["tr": "Geliştirici kimliği çalışan uygulamanınkiyle karşılaştırılır",
                                     "en": "The developer Team ID is compared against the running app's"],
        "set.upd.safety.fail":      ["tr": "Denetimlerden biri geçmezse indirilen dosya silinir ve hiçbir şey kurulmaz.",
                                     "en": "If any check fails the download is deleted and nothing is installed."],
        // Gelişmiş sekmesindeki `brew outdated` bölümünün başlığı. Eskiden
        // `set.updates` ("Güncellemeler") idi ve yeni sekmenin adıyla birebir
        // aynıydı — iki AYRI kavram (uygulama sürümü / Homebrew paketleri)
        // aynı sözcükle anılmamalı.
        "set.tab.brew":  ["tr": "Homebrew", "en": "Homebrew"],
        "set.brew.checkTitle": ["tr": "Güncellemeleri denetle", "en": "Check for updates"],
        "set.brew.checkDesc":  ["tr": "Homebrew'un paket listesini yeniler (brew update), sonra eskiyen formülleri BRAMPP'ın yönettikleri ve diğerleri diye ayırır. Hiçbir şeyi güncellemez.", "en": "Refreshes Homebrew's package list (brew update), then separates the outdated formulae BRAMPP manages from the rest. Upgrades nothing."],
        "set.brew.checkFailed": ["tr": "Denetim eksik kaldı, yeni sürümlerin hepsi görünmüyor olabilir: %@", "en": "The check is incomplete, some new versions may not be shown: %@"],
        "set.brew.group.managed":      ["tr": "BRAMPP'ın yönettikleri", "en": "Managed by BRAMPP"],
        "set.brew.group.managed.note": ["tr": "Web sunucusu, PHP, veritabanları ve diğer servisler — geliştirme ortamınızı doğrudan etkileyenler.", "en": "Web server, PHP, databases and the other services — the ones that directly affect your environment."],
        "set.brew.group.related":      ["tr": "Bağımlılıklar", "en": "Dependencies"],
        "set.brew.group.related.note": ["tr": "Yönetilen paketlerin bağımlılıkları. Yukarıdakileri yükseltirken çoğu zaten birlikte gelir; ayrı gösteriliyor ki yükseltmenin neden başka paketlere dokunduğu görünsün.", "en": "Dependencies of the managed packages. Most come along when you upgrade those; they are listed separately so it is visible why an upgrade touches other packages."],
        "set.brew.group.other":        ["tr": "Diğer paketler", "en": "Other packages"],
        "set.brew.group.other.note":   ["tr": "BRAMPP bunlara dokunmaz — makinenizde başka işler için kurulu formüller. Yükseltmek isterseniz seçebilirsiniz, ama gerekli değil.", "en": "BRAMPP does not touch these — formulae installed on your machine for other work. You can select them if you want, but nothing here requires it."],
        "set.brew.selected":        ["tr": "%d paket seçili", "en": "%d packages selected"],
        "set.brew.selectManaged":   ["tr": "Yönetilenleri seç", "en": "Select managed"],
        "set.brew.upgradeSelected": ["tr": "Seçilenleri güncelle", "en": "Upgrade selected"],
        "set.brew.upgrading":       ["tr": "Güncelleniyor…", "en": "Upgrading…"],
        "set.brew.restartNote":     ["tr": "Çalışan bir servis yükseltilirse BRAMPP onu yeniden başlatır: yükseltme ikiliyi değiştirir ama çalışan süreç eskisini tutmaya devam eder.", "en": "If a running service is upgraded, BRAMPP restarts it: an upgrade replaces the binary but the running process keeps the old one."],
        "set.brewUpdates.header":   ["tr": "Homebrew paketleri", "en": "Homebrew packages"],

        "set.about.domains":       ["tr": "Kayıtlı alan adları:", "en": "Registered domains:"],
        "set.about.domainsCount":  ["tr": "%d adet", "en": "%d total"],
        "set.updates.checking":    ["tr": "Denetleniyor…", "en": "Checking…"],
        "set.updates.check.btn":   ["tr": "Denetle", "en": "Check"],
        "set.updates.upToDate":    ["tr": "Tüm paketler güncel.", "en": "All packages up to date."],

        // ── Menü çubuğu ──
        "menu.startAll":  ["tr": "Tümünü Başlat", "en": "Start All"],
        "menu.stopAll":   ["tr": "Tümünü Durdur", "en": "Stop All"],
        // ── Native menü çubuğu (uygulamaya özel öğeler) ──
        "menu.about":        ["tr": "BRAMPP Hakkında", "en": "About BRAMPP"],
        "menu.credits":      ["tr": "Karaca Teknoloji (Macit Karaca)\n© 2023 – 2026 · MIT lisansı\nkaracatechnology.com", "en": "Karaca Teknoloji (Macit Karaca)\n© 2023 – 2026 · MIT license\nkaracatechnology.com"],
        "menu.hide":         ["tr": "BRAMPP'i Gizle", "en": "Hide BRAMPP"],
        "menu.hideOthers":   ["tr": "Diğerlerini Gizle", "en": "Hide Others"],
        "menu.showAll":      ["tr": "Tümünü Göster", "en": "Show All"],
        "menu.quitApp":      ["tr": "BRAMPP'ten Çık", "en": "Quit BRAMPP"],
        "quit.busyTitle":    ["tr": "Süren bir işlem var", "en": "Something is still running"],
        "quit.busyText":     ["tr": "“%@” bitmedi. Şimdi çıkarsanız yarıda kalır.", "en": "“%@” has not finished. Quitting now leaves it half done."],
        "quit.anyway":       ["tr": "Yine de Çık", "en": "Quit Anyway"],
        "menu.quitNoStop":   ["tr": "Servisleri Durdurmadan Çık", "en": "Quit Without Stopping Services"],
        "menu.services":     ["tr": "Servisler", "en": "Services"],
        "menu.restartApache": ["tr": "Apache Yeniden Başlat", "en": "Restart Apache"],
        "menu.refreshLight": ["tr": "Hafif Yenile", "en": "Light Refresh"],
        "menu.domain":       ["tr": "Alan Adı", "en": "Domain"],
        "menu.newDomain":    ["tr": "Yeni Alan Adı Ekle…", "en": "Add New Domain…"],
        "menu.dockStopQuit": ["tr": "Servisleri Durdur ve Kapat", "en": "Stop Services and Quit"],
        "menu.helpItem":     ["tr": "BRAMPP Yardımı", "en": "BRAMPP Help"],
        "set.launchAtLogin": ["tr": "Girişte BRAMPP'i başlat", "en": "Launch BRAMPP at login"],
        "svc.inputHint":     ["tr": "Kuruluma girdi gönder — gerekirse y / n yazın", "en": "Send input to the installer — type y / n if needed"],
        "dom.dependencies":  ["tr": "Bağımlılıklar", "en": "Dependencies"],
        "dom.dependenciesHint": ["tr": "Bu alan adı başlatılmadan önce seçili servisler otomatik başlatılır.", "en": "Selected services are started automatically before this domain starts."],
        "dom.depsNone":      ["tr": "Kurulu veritabanı/önbellek servisi yok", "en": "No installed database/cache services"],
        "dom.fieldName":     ["tr": "Alan Adı", "en": "Domain"],
        "dom.webServerLabel": ["tr": "Web Sunucusu", "en": "Web Server"],
        "menu.quit":      ["tr": "Çıkış", "en": "Quit"],
        "menu.running":   ["tr": "çalışıyor", "en": "running"],
        "menu.checking":  ["tr": "Kontrol ediliyor...", "en": "Checking..."],
        "menu.noServices": ["tr": "Yüklü servis bulunamadı", "en": "No installed services"],
        "menu.loadingStatus": ["tr": "Servis durumları alınıyor...", "en": "Loading service status..."],
        "menu.installHint": ["tr": "Ana pencereden servis kurabilirsiniz.", "en": "You can install services from the main window."],
        "menu.openMain":  ["tr": "Ana Pencereyi Aç", "en": "Open Main Window"],
        "menu.unavailable": ["tr": "Servis Yönetimi Kullanılamıyor", "en": "Service Management Unavailable"],
        "menu.stopped":   ["tr": "durdu", "en": "stopped"],
        "menu.noBrew":    ["tr": "Homebrew kurulu değil.", "en": "Homebrew is not installed."],
        "menu.setupIncomplete": ["tr": "Kurulum tamamlanmamış.", "en": "Setup is not complete."],
        "menu.disabled":  ["tr": "Devre dışı.", "en": "Disabled."],
        "svc.start":      ["tr": "Başlat", "en": "Start"],
        "svc.stop":       ["tr": "Durdur", "en": "Stop"],
        "svc.restart":    ["tr": "Yeniden Başlat", "en": "Restart"],

        // ── Loglar sekmesi ──
        "logs.title":      ["tr": "Loglar", "en": "Logs"],
        "logs.search":     ["tr": "Logda ara...", "en": "Search logs..."],
        "logs.noResult":   ["tr": "'%@' için sonuç bulunamadı", "en": "No results for '%@'"],
        "logs.empty":      ["tr": "Log dosyası boş", "en": "Log file is empty"],
        "logs.needBrew":   ["tr": "Log dosyalarını görüntülemek için Homebrew gerekiyor.", "en": "Homebrew is required to view log files."],

        // ── PHP Eklentileri sekmesi ──
        "ext.title":       ["tr": "PHP Eklentileri", "en": "PHP Extensions"],
        "ext.iniSettings": ["tr": "php.ini Ayarları", "en": "php.ini Settings"],
        "ext.install":     ["tr": "Kur", "en": "Install"],
        "ext.save":        ["tr": "Kaydet", "en": "Save"],
        "ext.noPhp":       ["tr": "Kurulu PHP sürümü bulunamadı", "en": "No installed PHP version found"],
        "ext.noPhpHint":   ["tr": "Servisler sekmesinden bir PHP sürümü kurabilirsiniz.", "en": "You can install a PHP version from the Services tab."],
        "ext.noPhpShort":  ["tr": "Kurulu PHP yok", "en": "No PHP installed"],
        "ext.resetDefaults": ["tr": "Varsayılanlara Dön", "en": "Reset to Defaults"],

        // ── Servisler sekmesi ──
        "svc.title":       ["tr": "Servisler", "en": "Services"],
        "svc.install":     ["tr": "Kur", "en": "Install"],
        "svc.uninstall":   ["tr": "Kaldır", "en": "Uninstall"],
        "svc.running":     ["tr": "Çalışıyor", "en": "Running"],
        "svc.stopped":     ["tr": "Durduruldu", "en": "Stopped"],
        "svc.installed":   ["tr": "Kurulu", "en": "Installed"],
        "svc.unknown":     ["tr": "Bilinmiyor", "en": "Unknown"],
        "db.adminerTag":   ["tr": "tek dosya, MySQL + PostgreSQL", "en": "single file, MySQL + PostgreSQL"],
        "db.adminerWeb":   ["tr": "Web Sunucusu", "en": "Web Server"],
        "svc.stoppedShort": ["tr": "Durdu", "en": "Stopped"],
        "svc.notInstalled": ["tr": "Kurulu Değil", "en": "Not Installed"],
        "svc.installedState": ["tr": "Kurulu", "en": "Installed"],
        "svc.starting":    ["tr": "Başlatılıyor", "en": "Starting"],
        "svc.stopping":    ["tr": "Durduruluyor", "en": "Stopping"],
        "svc.sort":        ["tr": "Sırala", "en": "Sort"],
        "svc.sort.category": ["tr": "Kategori", "en": "Category"],
        "svc.sort.name":   ["tr": "İsim", "en": "Name"],
        "svc.sort.status": ["tr": "Durum", "en": "Status"],
        "svc.all":         ["tr": "Tümü (A-Z)", "en": "All (A-Z)"],
        "svc.other":       ["tr": "Diğer", "en": "Other"],
        "svc.uninstall.confirm": ["tr": "Bu işlem geri alınamaz. Paket ve yapılandırma dosyaları silinecek.",
                                  "en": "This cannot be undone. The package and its config files will be removed."],
        // Kaldırma onayı, servise göre kurulur (ServiceManager.uninstallPlan): silinecek
        // yollar TÜRLERİYLE listelenir. Veri silinen servislerde onay YAZARAK alınır —
        // tek tıkla veritabanı kümesi gitmesin.
        "svc.uninstall.dataHeader":  ["tr": "⚠️ SİLİNECEK VERİ — geri getirilemez:",
                                      "en": "⚠️ DATA THAT WILL BE DESTROYED — unrecoverable:"],
        "svc.uninstall.configHeader":["tr": "Silinecek yapılandırma ve paket dosyaları:",
                                      "en": "Configuration and package files to be removed:"],
        // Silinmeyen ama DÜZENLENEN dosyalar (httpd.conf'tan include satırı çıkarılır)
        "svc.uninstall.editedHeader":["tr": "Düzenlenecek dosyalar (ilgili satırlar çıkarılır, dosya silinmez):",
                                     "en": "Files to be edited (matching lines removed, file kept):"],
        "svc.uninstall.preserved":   ["tr": "Korunacak (silinmez):", "en": "Kept (not removed):"],
        "svc.uninstall.dataWarn.databases": ["tr": "Bu dizindeki TÜM veritabanlarınız silinir. Silmeden önce Veritabanı sekmesinden dışa aktarın.",
                                             "en": "ALL of your databases in that directory are deleted. Export them from the Databases tab first."],
        "svc.uninstall.dataWarn.packages":  ["tr": "Bu dizinlerdeki TÜM kurulu paketler (site-packages) silinir.",
                                             "en": "ALL installed packages (site-packages) in those directories are deleted."],
        "svc.uninstall.dataWarn.generic":   ["tr": "Bu dizinlerdeki verileriniz silinir.",
                                             "en": "Your data in those directories is deleted."],
        // %@ = servis adı (kullanıcı bunu yazacak)
        "svc.uninstall.typeToConfirm": ["tr": "Onaylamak için servis adını yazın: %@",
                                        "en": "Type the service name to confirm: %@"],
        // %@ = servis adı
        "svc.uninstall.dataTitle": ["tr": "%@ ve VERİLERİ silinsin mi?", "en": "Delete %@ and its data?"],
        // Yazarak onay penceresi (sheet). Yıkıcı düğme kapalıyken NEDEN kapalı olduğu
        // görünür olmalı — sessizce hiçbir şey yapmayan bir tıklama olmasın. %@ = servis adı
        "svc.uninstall.mismatch":  ["tr": "Silmeyi başlatmak için tam olarak “%@” yazın.",
                                    "en": "Type exactly “%@” to enable deletion."],
        "svc.uninstall.matched":   ["tr": "Ad eşleşti — silme düğmesi etkin.",
                                    "en": "Name matched — the delete button is enabled."],
        "svc.uninstall.fieldLabel":["tr": "Servis adı", "en": "Service name"],
        "svc.apachePorts": ["tr": "Apache Port Ayarları", "en": "Apache Port Settings"],
        "svc.nginxPorts":  ["tr": "Nginx Port Ayarları", "en": "Nginx Port Settings"],
        "svc.httpPort":    ["tr": "HTTP Port", "en": "HTTP Port"],
        "svc.httpsPort":   ["tr": "HTTPS Port", "en": "HTTPS Port"],
        "svc.portHint":    ["tr": "Geçerli port numaraları giriniz (1–65535, HTTP ≠ HTTPS)", "en": "Enter valid port numbers (1–65535, HTTP ≠ HTTPS)"],
        "svc.uninstall.title": ["tr": "%@ Kaldırılsın mı?", "en": "Remove %@?"],
        "svc.saveRestart": ["tr": "Kaydet ve Yeniden Başlat", "en": "Save & Restart"],
        "cat.webServer":   ["tr": "Web Sunucusu", "en": "Web Server"],
        "cat.database":    ["tr": "Veritabanı", "en": "Database"],

        // ── Yedekleme / Konsol (ContentView) ──
        "backup.title":    ["tr": "Yedekle / Geri Yükle", "en": "Backup / Restore"],
        "backup.settingsNote": ["tr": "Domainleri, ayarları, vhost'ları ve SSL sertifikalarını yedekleyin veya geri yükleyin.", "en": "Back up or restore domains, settings, vhosts and SSL certificates."],
        "svc.showInstallable": ["tr": "Kurulabilir servisleri göster", "en": "Show installable services"],
        "svc.hideInstallable": ["tr": "Kurulabilirleri gizle", "en": "Hide installable"],
        "set.autoStartPick":   ["tr": "Açılışta başlatılacak servisleri seçin:", "en": "Choose services to start at launch:"],
        "set.autoStartNoServices": ["tr": "Henüz kurulu servis yok", "en": "No installed services yet"],
        "dom.python.useVenv":  ["tr": "Virtual Environment Kullan", "en": "Use Virtual Environment"],
        "dom.python.detected": ["tr": "Tespit edildi: %@", "en": "Detected: %@"],
        "dom.portReserved":    ["tr": "Bu port bir web sunucusu tarafından kullanılıyor", "en": "This port is used by a web server"],
        "dom.nameInvalid":     ["tr": "Geçersiz alan adı — yalnızca harf, rakam, tire ve nokta kullanılabilir", "en": "Invalid domain name — only letters, digits, hyphens and dots are allowed"],
        "dom.nameTaken":       ["tr": "Bu alan adı zaten mevcut", "en": "This domain name already exists"],
        "db.mariaTCPOk":       ["tr": "root@localhost TCP erişimi yapılandırılmış — root / boş parola ile bağlanabilirsiniz", "en": "root@localhost TCP access is configured — connect with root / empty password"],
        "set.mcp.title":       ["tr": "MCP Sunucusu", "en": "MCP Server"],
        "set.mcp.enable":      ["tr": "MCP sunucusunu etkinleştir", "en": "Enable MCP server"],
        "set.mcp.port":        ["tr": "Port", "en": "Port"],
        "set.mcp.running":     ["tr": "Çalışıyor", "en": "Running"],
        "set.mcp.stopped":     ["tr": "Kapalı", "en": "Off"],
        "set.mcp.copyUrl":     ["tr": "URL'yi Kopyala", "en": "Copy URL"],
        "set.mcp.portHint":    ["tr": "Port değişikliği sunucuyu yeniden başlatır", "en": "Changing the port restarts the server"],
        "set.mcp.startError":  ["tr": "MCP sunucusu başlatılamadı: %@", "en": "MCP server failed to start: %@"],
        "backup.list":     ["tr": "Yedekler", "en": "Backups"],
        "backup.none":     ["tr": "Henüz yedek yok", "en": "No backups yet"],
        "backup.restore":  ["tr": "Geri Yükle", "en": "Restore"],
        "backup.actions":  ["tr": "İşlemler", "en": "Actions"],
        "backup.create":   ["tr": "Yedek Oluştur", "en": "Create Backup"],
        "backup.create.desc": ["tr": "Mevcut domain listesi ve ayarları yedekler.", "en": "Backs up the current domain list and settings."],
        "backup.exportImport": ["tr": "Dışa / İçe Aktar", "en": "Export / Import"],
        "backup.exportImport.desc": ["tr": "Domain listesini JSON dosyası olarak paylaşın.", "en": "Share the domain list as a JSON file."],
        "backup.confirmTitle": ["tr": "Geri Yükleme Onayı", "en": "Confirm Restore"],

        // ── Yedek silme onayı ────────────────────────────────────────────────
        "backup.deleteConfirmTitle": ["tr": "Yedeği Sil", "en": "Delete Backup"],
        "backup.deleteConfirmMsg":   ["tr": "'%@' yedeği Çöp Kutusu'na taşınacak. Bu yedekten geri yükleme yapamazsınız.",
                                      "en": "The '%@' backup will be moved to the Trash. You will not be able to restore from it."],

        // ── İşlem sonucu uyarıları (başarısızlık artık yutulmuyor) ───────────
        "backup.resultOkTitle":   ["tr": "Tamamlandı", "en": "Done"],
        "backup.resultFailTitle": ["tr": "İşlem Başarısız", "en": "Operation Failed"],
        "backup.createFailMsg":   ["tr": "Yedek alınamadı. Ayrıntılar için konsol çıktısına bakın.",
                                   "en": "The backup could not be created. See the console output for details."],
        "backup.restoreOkMsg":    ["tr": "Yedek geri yüklendi. Değişikliklerin geçerli olması için uygulamayı yeniden başlatın.",
                                   "en": "Backup restored. Restart the app for the changes to take effect."],
        "backup.hostsFailMsg":    ["tr": "Alan adları geldi ancak /etc/hosts satırları eklenemedi (sebebi konsolda); eklenene kadar tarayıcıda açılmazlar. Eklemek için alan adlarından birini devre dışı bırakıp yeniden etkinleştirin; hepsinin satırları birlikte yazılır. O alan adının vhost dosyası yeniden üretilir: elle düzenlemediğiniz birini seçin.",
                                   "en": "The domains were brought in, but their /etc/hosts entries could not be added (the reason is in the console); until they are, the domains will not open in the browser. To add them, disable one of the domains and enable it again; the lines of all of them are written together. That domain's vhost file is regenerated: pick one you have not edited by hand."],
        "backup.restoreFailMsg":  ["tr": "Geri yükleme tamamlanamadı; bazı dosyalar eski halinde kalmış olabilir. Ayrıntılar için konsol çıktısına bakın.",
                                   "en": "The restore did not complete; some files may be left unchanged. See the console output for details."],
        "backup.deleteFailMsg":   ["tr": "Yedek silinemedi. Ayrıntılar için konsol çıktısına bakın.",
                                   "en": "The backup could not be deleted. See the console output for details."],

        // ── İçe aktarma onayı ────────────────────────────────────────────────
        "backup.importPanelMsg":     ["tr": "Dışa aktarılmış domain JSON dosyasını seçin",
                                      "en": "Choose an exported domain JSON file"],
        "backup.importConfirmTitle": ["tr": "İçe Aktarmayı Onayla", "en": "Confirm Import"],
        // %@1 = dosya adı, %@2 = gelecek alan adı sayısı, %@3 = mevcut (silinecek) sayı
        "backup.importConfirmMsg":   ["tr": "'%@' dosyasındaki %@ alan adı içe aktarılacak. Mevcut listedeki %@ alan adı YERİNE geçecek (kaydı silinir; işlem öncesi otomatik yedek alınır).",
                                      "en": "'%@' contains %@ domain(s) to import. They REPLACE the %@ domain(s) in the current list (their records are removed; an automatic backup is taken first)."],
        "console.title":   ["tr": "Konsol", "en": "Console"],
        "cv.exportDomains": ["tr": "Alan Adlarını Dışa Aktar", "en": "Export Domains"],
        "cv.importDomains": ["tr": "Alan Adlarını İçe Aktar", "en": "Import Domains"],
        "cv.refresh":      ["tr": "Yenile", "en": "Refresh"],

        // ── Veritabanı sekmesi ──
        "db.deleteTitle":  ["tr": "Veritabanı Sil", "en": "Delete Database"],
        "db.delete":       ["tr": "Sil", "en": "Delete"],
        "db.deleteConfirm": ["tr": "'%@' veritabanı kalıcı olarak silinecek. Bu işlem geri alınamaz.", "en": "Database '%@' will be permanently deleted. This cannot be undone."],
        "db.adminer.removeTitle": ["tr": "Adminer'i Kaldır", "en": "Remove Adminer"],
        "db.adminer.removeMsg": ["tr": "Adminer dosyası ve Apache/Nginx yapılandırmaları silinecek.", "en": "The Adminer file and Apache/Nginx configs will be removed."],
        "db.opError":      ["tr": "Veritabanı İşlem Hatası", "en": "Database Operation Error"],
        "common.ok":       ["tr": "Tamam", "en": "OK"],
        "common.save":     ["tr": "Kaydet", "en": "Save"],
        "common.delete":   ["tr": "Sil", "en": "Delete"],
        "common.refresh":  ["tr": "Yenile", "en": "Refresh"],
        "common.general":  ["tr": "Genel", "en": "General"],
        "common.status":   ["tr": "Durum", "en": "Status"],
        "db.installFromServices": ["tr": "Servisler sekmesinden kurabilirsiniz", "en": "You can install it from the Services tab"],
        "db.adminerInstall":  ["tr": "Adminer Kur", "en": "Install Adminer"],
        "db.phpMyAdminInstall": ["tr": "phpMyAdmin Kur", "en": "Install phpMyAdmin"],
        "dom.autoRefresh": ["tr": "Otomatik Yenile", "en": "Auto Refresh"],
        "dom.buildInstall": ["tr": "Derle / Kur", "en": "Build / Install"],
        "dom.hideLog":     ["tr": "Logu Gizle", "en": "Hide Log"],
        "dom.maxSize":     ["tr": "Maks. Boyut", "en": "Max Size"],
        "dom.newDomain":   ["tr": "Yeni Alan Adı", "en": "New Domain"],
        "svc.yes":         ["tr": "Evet (y)", "en": "Yes (y)"],
        "common.remove":   ["tr": "Kaldır", "en": "Remove"],
        "common.start":    ["tr": "Başlat", "en": "Start"],
        "common.create":   ["tr": "Oluştur", "en": "Create"],
        "db.notInstalled": ["tr": "%@ kurulu değil", "en": "%@ is not installed"],
        "db.notRunning":   ["tr": "%@ çalışmıyor", "en": "%@ is not running"],
        "db.conn.pg":      ["tr": "Bağlantı Bilgileri — PostgreSQL %@", "en": "Connection Info — PostgreSQL %@"],
        "db.conn.maria":   ["tr": "Bağlantı Bilgileri", "en": "Connection Info"],
        "db.conn.redis":   ["tr": "Bağlantı Bilgileri — Redis", "en": "Connection Info — Redis"],
        "db.user":         ["tr": "Kullanıcı", "en": "User"],
        "db.password":     ["tr": "Parola", "en": "Password"],
        "db.empty":        ["tr": "(boş)", "en": "(empty)"],
        "db.command":      ["tr": "Komut", "en": "Command"],
        "db.database":     ["tr": "Veritabanı", "en": "Database"],
        "db.pg.firstConfig": ["tr": "İlk Yapılandırma", "en": "Initial Setup"],
        "db.pg.firstConfigDesc": ["tr": "trust auth, postgres superuser, boş şifre, test DB", "en": "trust auth, postgres superuser, empty password, test DB"],
        "db.configure":    ["tr": "Yapılandır", "en": "Configure"],
        "db.databases":    ["tr": "Veritabanları", "en": "Databases"],
        "db.restore":      ["tr": "Geri Yükle…", "en": "Restore…"],
        "db.restore.help": ["tr": ".sql dökümünü bir veritabanına geri yükle", "en": "Restore a .sql dump into a database"],
        "db.newDB":        ["tr": "Yeni DB", "en": "New DB"],
        "db.noDatabases":  ["tr": "Veritabanı bulunamadı", "en": "No databases found"],
        "db.dump.help":    ["tr": "Yedek al (.sql dökümü)", "en": "Back up (.sql dump)"],
        "db.saveSettings": ["tr": "Ayarları Kaydet", "en": "Save Settings"],
        "db.mariaTCP":     ["tr": "root@localhost TCP erişimi", "en": "root@localhost TCP access"],
        "db.mariaTCPDesc": ["tr": "Homebrew MariaDB unix_socket auth kullanır. TCP bağlantısı (phpMyAdmin, VS Code vb.) için mysql_native_password yapılandırması gereklidir.", "en": "Homebrew MariaDB uses unix_socket auth. A TCP connection (phpMyAdmin, VS Code, etc.) requires mysql_native_password configuration."],
        "db.mariaTCPConfig": ["tr": "root@localhost Yapılandır", "en": "Configure root@localhost"],
        "db.rootPassword.title": ["tr": "root parolası kaldırılsın mı?", "en": "Remove the root password?"],
        "db.rootPassword.msg": ["tr": "MariaDB'nin root kullanıcısında parola var. Kaldırırsanız bu Mac'teki her program veritabanına parolasız bağlanabilir; bu parolayı kullanan siteler ve araçlar ise bağlanamaz.\n\nKaldırmazsanız phpMyAdmin'e parolayla girersiniz; BRAMPP'in veritabanı listesi ve yedeği de ancak parola ~/.my.cnf dosyasının [client] bölümünde yazılıysa çalışır. Kaldırırsanız oradan da silin.", "en": "The MariaDB root user has a password. If you remove it, every program on this Mac can connect to the database without one, and sites and tools that use this password can no longer connect.\n\nIf you keep it, sign in to phpMyAdmin with the password; BRAMPP can list and back up databases only if the password is in the [client] section of ~/.my.cnf. If you remove it, delete it there too."],
        "db.rootPassword.remove": ["tr": "Parolayı Kaldır", "en": "Remove Password"],
        "db.pma.desc":     ["tr": "MariaDB web yönetim arayüzü", "en": "MariaDB web admin UI"],
        "db.pma.open":     ["tr": "phpMyAdmin Aç", "en": "Open phpMyAdmin"],
        "db.redis.hint":   ["tr": "Redis'i terminalden yönetmek için `redis-cli` kullanın. (Redis için standart bir web arayüzü gelmez.)", "en": "Use `redis-cli` to manage Redis from the terminal. (Redis has no standard web UI.)"],
        "db.create.title": ["tr": "Yeni Veritabanı Oluştur", "en": "Create New Database"],
        "db.create.name":  ["tr": "Veritabanı adı", "en": "Database name"],
        "db.restore.title": ["tr": "Veritabanını Geri Yükle", "en": "Restore Database"],
        "db.restore.target": ["tr": "Hedef veritabanı", "en": "Target database"],
        "db.version":       ["tr": "Versiyon", "en": "Version"],

        // ── Domainler sekmesi ──
        "dom.title":       ["tr": "Alan Adları", "en": "Domains"],
        "dom.new":         ["tr": "Yeni Alan Adı", "en": "New Domain"],
        "dom.search":      ["tr": "Alan adı ara…", "en": "Search domains…"],
        "dom.deleteTitle": ["tr": "Domain Sil", "en": "Delete Domain"],
        // Site klasörünün KALDIĞI açıkça yazılır. Eskiden yalnızca "silinecek, geri
        // alınamaz" diyordu ve kullanıcı dosyalarının da gittiğini sanabiliyordu —
        // oysa removeDomain sitePath'e hiç dokunmaz (bilerek: içinde kullanıcının
        // kendi kodu var).
        "dom.deleteMsg":   ["tr": "'%@' silinecek: vhost, sertifika, /etc/hosts girişi ve log dosyaları. Site klasörünüz ve içindekiler yerinde kalır. Bu işlem geri alınamaz.",
                            "en": "'%@' will be deleted: its vhost, certificate, /etc/hosts entry and log files. Your site folder and everything in it stays. This cannot be undone."],
        "dom.hostsFailed.title":  ["tr": "hosts kaydı yapılamadı", "en": "Could not write the hosts entry"],
        "dom.hostsFailed.msg":    ["tr": "'%@' için /etc/hosts kaydı yapılamadı (sebebi konsolda). Bu kayıt olmadan alan adı tarayıcıda açılmaz.\n\nAtlarsanız alan adı kayıtsız oluşturulur; kaydı sonradan, alan adını devre dışı bırakıp yeniden etkinleştirerek ekleyebilirsiniz. İptal ederseniz hiçbir şey oluşturulmaz.",
                                   "en": "The /etc/hosts entry for '%@' could not be written (the reason is in the console). Without it, the domain will not open in the browser.\n\nIf you skip, the domain is created without the entry; you can add it later by disabling the domain and enabling it again. If you cancel, nothing is created."],
        "dom.hostsFailed.enableMsg": ["tr": "'%@' etkinleştirildi ancak /etc/hosts kaydı yapılamadı (sebebi konsolda), bu yüzden tarayıcıda açılmaz. Yeniden denemek için devre dışı bırakıp yeniden etkinleştirin.",
                                      "en": "'%@' was enabled, but its /etc/hosts entry could not be written (the reason is in the console), so it will not open in the browser. To try again, disable the domain and enable it again."],
        "dom.hostsFailed.skip":   ["tr": "Atla ve devam et", "en": "Skip and continue"],
        "dom.hostsFailed.cancel": ["tr": "İptal et", "en": "Cancel"],
        "dom.noResult":    ["tr": "'%@' için domain bulunamadı", "en": "No domains found for '%@'"],
        "dom.empty":       ["tr": "Henüz domain eklenmemiş", "en": "No domains added yet"],
        "dom.emptyHint":   ["tr": "Yeni bir domain ekleyerek başlayın", "en": "Get started by adding a domain"],
        "dom.disabled":    ["tr": "Devre dışı", "en": "Disabled"],
        "dom.running":     ["tr": "Çalışıyor", "en": "Running"],
        "dom.notRunning":  ["tr": "Çalışmıyor", "en": "Not running"],
        "dom.pidTip":      ["tr": "Çalışan süreç PID: %@", "en": "Running process PID: %@"],
        "dom.configExists": ["tr": "BRAMPP config mevcut", "en": "BRAMPP config present"],
        "dom.openApache":  ["tr": "Apache üzerinden aç (:80 / :443)", "en": "Open via Apache (:80 / :443)"],
        "dom.openNginx":   ["tr": "Nginx üzerinden aç (:8080 / :8443)", "en": "Open via Nginx (:8080 / :8443)"],
        "dom.finder":      ["tr": "Finder'da Aç", "en": "Reveal in Finder"],
        "dom.settings":    ["tr": "Domain Ayarları", "en": "Domain Settings"],
        "dom.logs":        ["tr": "Log Kayıtları", "en": "Logs"],
        "dom.testConn":    ["tr": "Bağlantıyı Test Et", "en": "Test Connection"],
        "dom.rename":      ["tr": "Yeniden Adlandır", "en": "Rename"],
        "dom.disable":     ["tr": "Devre Dışı Bırak", "en": "Disable"],
        "dom.enable":      ["tr": "Etkinleştir", "en": "Enable"],
        "dom.delete":      ["tr": "Sil", "en": "Delete"],
        "dom.appLog":      ["tr": "Uygulama Log", "en": "App Log"],
        "dom.rename.hostsFailed": ["tr": "'%@' olarak yeniden adlandırıldı ancak /etc/hosts güncellenemedi (sebebi konsolda), bu yüzden tarayıcıda açılmaz. Yeniden denemek için devre dışı bırakıp yeniden etkinleştirin.",
                                   "en": "Renamed to '%@', but /etc/hosts could not be updated (the reason is in the console), so it will not open in the browser. To try again, disable the domain and enable it again."],
        "dom.rename.shareStopFailed": ["tr": "Açık paylaşım kapatılamadığı için ad değiştirilmedi. Servisler sekmesinden cloudflared'i durdurup yeniden deneyin.",
                                      "en": "The name was not changed because its open share could not be closed. Stop cloudflared from the Services tab and try again."],
        "dom.rename.title": ["tr": "Domaini Yeniden Adlandır", "en": "Rename Domain"],
        "dom.rename.ssl":  ["tr": "SSL sertifikası yeni ad için yeniden üretilecek (mkcert).", "en": "The SSL certificate will be regenerated for the new name (mkcert)."],
        "dom.rename.applying": ["tr": "Uygulanıyor…", "en": "Applying…"],
        "dom.env.empty":   ["tr": "Henüz değişken eklenmemiş", "en": "No variables added yet"],
        "dom.env.add":     ["tr": "Değişken Ekle", "en": "Add Variable"],
        // Geçersiz anahtar start.sh'a hiç yazılmaz — kaydetmeden önce uyarılır
        "dom.env.keyInvalid": ["tr": "Geçersiz anahtar: harf veya _ ile başlamalı, yalnızca harf, rakam ve _ içerebilir (boşluk yok).",
                               "en": "Invalid key: must start with a letter or _, and may contain only letters, digits and _ (no spaces)."],
        "dom.settingsTitle": ["tr": "Domain Ayarları — %@", "en": "Domain Settings — %@"],
        "dom.ssl.enableHint": ["tr": "Kaydedilince sertifika üretilip HTTPS etkinleştirilir", "en": "A certificate is generated and HTTPS is enabled on save"],
        "dom.httpsRedirect": ["tr": "HTTP → HTTPS Yönlendirme", "en": "HTTP → HTTPS Redirect"],
        "dom.redirectOn":  ["tr": "HTTP trafiği otomatik HTTPS'e yönlendirilir", "en": "HTTP traffic is auto-redirected to HTTPS"],
        "dom.redirectOff": ["tr": "HTTP ve HTTPS portları bağımsız aktif", "en": "HTTP and HTTPS ports are independently active"],
        "dom.spa":         ["tr": "SPA yönlendirme (history fallback)", "en": "SPA routing (history fallback)"],
        "dom.spaHint":     ["tr": "Bulunamayan yollar index.html'e düşer — React/Vue Router uygulamaları için.", "en": "Unmatched paths fall back to index.html — for React/Vue Router apps."],
        "dom.php.note":    ["tr": "Kaydedildiğinde Apache yapılandırması yeniden oluşturulur.", "en": "Apache config is regenerated on save."],
        "dom.appSettings": ["tr": "Uygulama Ayarları", "en": "Application Settings"],
        "dom.startCmd":    ["tr": "Başlatma Komutu", "en": "Start Command"],
        "dom.buildRun":    ["tr": "Çalışıyor...", "en": "Running..."],
        "dom.showLog":     ["tr": "Logu Göster", "en": "Show Log"],
        "dom.env.note":    ["tr": "NODE_ENV ve PORT otomatik eklenir. Buradakiler start.sh'a yansıtılır.", "en": "NODE_ENV and PORT are added automatically. These are reflected into start.sh."],
        "dom.env.title":   ["tr": "Ortam Değişkenleri (ENV)", "en": "Environment Variables (ENV)"],
        "dom.jsonLoad":    ["tr": "JSON Yükle", "en": "Load JSON"],
        "dom.configLoad":  ["tr": "Config Yükle", "en": "Load Config"],
        "dom.configLoadHelp": ["tr": "Application Support'taki .brampp.json'u yükle", "en": "Load .brampp.json from Application Support"],
        "dom.node.settings": ["tr": "Node.js Ayarları", "en": "Node.js Settings"],
        "dom.node.note":   ["tr": "Kaydedilince start.sh yeni sürümün PATH'i ile yeniden üretilir; çalışan uygulama yeniden başlatılır.", "en": "On save, start.sh is regenerated with the new version's PATH; a running app is restarted."],
        "dom.dotnet.note": ["tr": "Kaydedilince .csproj hedef framework'ü güncellenir ve proje yeniden derlenir.", "en": "On save, the .csproj target framework is updated and the project is rebuilt."],
        "dom.python.settings": ["tr": "Python Ayarları", "en": "Python Settings"],
        "dom.proxy":       ["tr": "Proxy Ayarları", "en": "Proxy Settings"],
        "dom.filePaths":   ["tr": "Dosya Yolları", "en": "File Paths"],
        "dom.docRootPh":   ["tr": "Özel yol — boş bırakılırsa varsayılan", "en": "Custom path — leave blank for default"],
        "dom.select":      ["tr": "Seç…", "en": "Choose…"],
        "dom.resetDefault": ["tr": "Varsayılana dön", "en": "Reset to default"],
        "dom.siteFolder":  ["tr": "Site Klasörü", "en": "Site Folder"],
        "dom.logFile":     ["tr": "Log Dosyası", "en": "Log File"],
        "dom.hyConfig":    ["tr": "BRAMPP Config", "en": "BRAMPP Config"],
        "dom.selectDocRoot": ["tr": "Document Root Klasörü Seç", "en": "Select Document Root Folder"],
        "dom.selectHYConfig": ["tr": "BRAMPP Config Dosyası Seç", "en": "Select BRAMPP Config File"],
        "dom.websocket":   ["tr": "WebSocket Desteği", "en": "WebSocket Support"],
        "dom.sse":         ["tr": "Proxy önbelleklemeyi kapatır — Server-Sent Events ve uzun poll için", "en": "Disables proxy buffering — for Server-Sent Events and long polling"],
        "dom.http2On":     ["tr": "HTTPS bağlantısında HTTP/2 protokolü etkinleştirilir (http2 on)", "en": "Enables HTTP/2 on HTTPS connections (http2 on)"],
        "dom.http2Nginx":  ["tr": "HTTP/2 Nginx ile kullanılabilir", "en": "HTTP/2 is available with Nginx"],
        "dom.bodySizePh":  ["tr": "Örn: 10m, 100m, 1g", "en": "e.g. 10m, 100m, 1g"],
        "dom.bodyNginx":   ["tr": "Nginx: client_max_body_size  ·  Boş bırakırsanız sunucu varsayılanı kullanılır", "en": "Nginx: client_max_body_size  ·  Server default is used if left blank"],
        "dom.bodyApache":  ["tr": "Apache: LimitRequestBody  ·  Boş bırakırsanız sunucu varsayılanı kullanılır", "en": "Apache: LimitRequestBody  ·  Server default is used if left blank"],
        "dom.logType":     ["tr": "Log Türü", "en": "Log Type"],
        "dom.openFile":    ["tr": "Dosyayı Aç", "en": "Open File"],
        "dom.logEmpty":    ["tr": "Log içeriği bulunamadı.", "en": "No log content found."],
        "dom.example":     ["tr": "Örnek: projem.test, api.test", "en": "Example: myproject.test, api.test"],
        "dom.docRootHint": ["tr": "Seçilen klasör kullanılır — mevcut dosyalar korunur, klasör boşsa örnek proje dosyası eklenir.", "en": "The selected folder is used — existing files are preserved; if empty, a sample project file is added."],
        "dom.appPortHint": ["tr": "Nginx bu porta yönlendirme yapar", "en": "Nginx proxies to this port"],
        "dom.python.venvHint": ["tr": "Öneri: Projeyi oluşturduktan sonra proje dizininde 'python -m venv venv' çalıştırın.", "en": "Tip: After creating the project, run 'python -m venv venv' in the project directory."],
        "dom.redirectOn2": ["tr": "HTTP trafiği otomatik olarak HTTPS'e yönlendirilir", "en": "HTTP traffic is automatically redirected to HTTPS"],
        "dom.sslWarn":     ["tr": "Tarayıcınızda SSL uyarısı göreceksiniz. CA'yı 'Servisler' sekmesinden kurabilirsiniz.", "en": "You'll see an SSL warning in your browser. Install the CA from the 'Services' tab."],
        "dom.creating":    ["tr": "Oluşturuluyor...", "en": "Creating..."],
        "dom.staticNoVer": ["tr": "Static site için versiyon gerekmez", "en": "No version needed for static sites"],
        "dom.configLoaded": ["tr": "Config Yüklendi", "en": "Config Loaded"],
        "dom.startStop.start": ["tr": "Başlat", "en": "Start"],
        "dom.startStop.stop":  ["tr": "Durdur", "en": "Stop"],
        "dom.rename.desc": ["tr": "'%@' domaininin adını değiştirir. Vhost, SSL sertifikası, hosts girişi ve (varsayılan konumdaysa) site klasörü yeni ada taşınır. Çalışan uygulama yeni adla yeniden başlatılır.", "en": "Renames the domain '%@'. The vhost, SSL certificate, hosts entry and (if in the default location) the site folder are moved to the new name. A running app is restarted with the new name."],
        "dom.venvNotFound": ["tr": "venv/, .venv/ veya env/ bulunamadı — brew python kullanılacak", "en": "venv/, .venv/ or env/ not found — brew python will be used"],
        "dom.venvAutoDetect": ["tr": "venv/, .venv/ veya env/ dizini proje oluşturulunca otomatik tespit edilir", "en": "venv/, .venv/ or env/ is auto-detected once the project is created"],
        "dom.grpcNginx":   ["tr": "gRPC Nginx ile kullanılabilir", "en": "gRPC is available with Nginx"],
        "dom.portTemplate": ["tr": "{PORT} otomatik olarak port numarasıyla değiştirilir — portu sonradan değiştirseniz bile komut güncel kalır.", "en": "{PORT} is automatically replaced with the port number — the command stays correct even if you change the port later."],
        "dom.createSSLTitle": ["tr": "SSL Sertifikası Oluştur", "en": "Create SSL Certificate"],
        "dom.sslUsedHint": ["tr": "mkcert sertifikası kullanılır; kapatılırsa yalnızca HTTP", "en": "mkcert certificate is used; if disabled, HTTP only"],
        "dom.jsonLoadHelp": ["tr": ".brampp.json veya başka bir JSON dosyasını yükle", "en": "Load .brampp.json or another JSON file"],
        "dom.docRootDefault": ["tr": "Varsayılan: %@  ·  Kaydedilince VHost config yeniden oluşturulur.", "en": "Default: %@  ·  VHost config is regenerated on save."],
        "dom.loadedOk":    ["tr": "%@ başarıyla yüklendi. Kaydetmek için 'Kaydet' butonuna basın.", "en": "%@ loaded successfully. Press 'Save' to apply."],
        "dom.selectJSONConfig": ["tr": "JSON Config Dosyası Seç", "en": "Select JSON Config File"],
        "dom.buildRunHint": ["tr": "Varsayılan: %@  ·  Domain oluşturulduktan sonra ayarlardan çalıştırın.", "en": "Default: %@  ·  Run from settings after creating the domain."],

        // ── Kurulum Sihirbazı ──
        "wiz.title":       ["tr": "Kurulum Sihirbazı", "en": "Setup Wizard"],
        "wiz.step1":       ["tr": "1/4 — Hoş Geldiniz", "en": "1/4 — Welcome"],
        "wiz.step2":       ["tr": "2/4 — Paket Kontrolü ve Kurulum", "en": "2/4 — Package Check & Install"],
        "wiz.step3":       ["tr": "3/4 — Yapılandırma", "en": "3/4 — Configuration"],
        "wiz.step4":       ["tr": "4/4 — Tamamlandı", "en": "4/4 — Done"],
        "wiz.welcome":     ["tr": "Hoş Geldiniz!", "en": "Welcome!"],
        "wiz.welcomeDesc": ["tr": "Bu sihirbaz local development ortamınızı kurmanıza yardımcı olacak.", "en": "This wizard will help you set up your local development environment."],
        "wiz.pkgTitle":    ["tr": "Paket Kontrolü ve Kurulum", "en": "Package Check & Install"],
        "wiz.pkgDesc":     ["tr": "Her paketin durumunu kontrol edip, eksik olanları kurabilirsiniz.", "en": "Check the status of each package and install any that are missing."],
        "wiz.configTitle": ["tr": "Yapılandırma", "en": "Configuration"],
        "wiz.configDesc":  ["tr": "Aşağıdaki başlıkları açarak hangi adımların tamamlandığını ve hangi yapılandırmaların eksik olduğunu kontrol edin.", "en": "Expand the sections below to check which steps are complete and which configurations are missing."],
        "wiz.optional":    ["tr": "İsteğe bağlı", "en": "Optional"],
        "wiz.done":        ["tr": "Tamamlandı", "en": "Done"],
        "wiz.waitConsole": ["tr": "Konsol çıktısı bekleniyor...", "en": "Waiting for console output..."],
        "wiz.complete":    ["tr": "Kurulum Tamamlandı!", "en": "Setup Complete!"],
        "wiz.nextSteps":   ["tr": "Sonraki Adımlar:", "en": "Next Steps:"],
        "wiz.startDev":    ["tr": "Geliştirmeye başlayın!", "en": "Start developing!"],
        "wiz.hideCompleted": ["tr": "Tamamlananları gizle", "en": "Hide completed"],
        "wiz.showCompleted": ["tr": "Tamamlananları göster", "en": "Show completed"],
        "wiz.configure":   ["tr": "Yapılandır", "en": "Configure"],
        "wiz.back":        ["tr": "Geri", "en": "Back"],
        "wiz.next":        ["tr": "Devam", "en": "Continue"],
        "wiz.finish":      ["tr": "Bitir", "en": "Finish"],
        "wiz.console":     ["tr": "Konsol", "en": "Console"],
        "wiz.installing":  ["tr": "• Kuruluyor", "en": "• Installing"],
        "wiz.defaultPHP":  ["tr": "Varsayılan PHP sürümü", "en": "Default PHP version"],
        "wiz.dbOptional":  ["tr": "Veritabanı sunucusu (isteğe bağlı)", "en": "Database server (optional)"],
        "wiz.webDbOptional": ["tr": "Web veritabanı yönetim aracı (isteğe bağlı)", "en": "Web database management tool (optional)"],
        // Config grup başlıkları
        "wiz.g.apache":    ["tr": "Apache Yapılandırması", "en": "Apache Configuration"],
        "wiz.g.apache.sub": ["tr": "HTTP 80, include ve modül ayarları", "en": "HTTP 80, includes and module settings"],
        "wiz.g.php":       ["tr": "PHP 8.3 Yapılandırması", "en": "PHP 8.3 Configuration"],
        "wiz.g.php.sub":   ["tr": "PHP-FPM portu ve çalışma ayarları", "en": "PHP-FPM port and runtime settings"],
        "wiz.g.mkcert":    ["tr": "mkcert Durumu", "en": "mkcert Status"],
        "wiz.g.mkcert.sub": ["tr": "CA kurulumu ve güven kontrolleri", "en": "CA installation and trust checks"],
        "wiz.g.localhost": ["tr": "localhost Kurulumu", "en": "localhost Setup"],
        "wiz.g.localhost.sub": ["tr": "Yerel yayın, sertifika ve HTTPS tanımı", "en": "Local serving, certificate and HTTPS definition"],
        "wiz.g.mariadb":   ["tr": "MariaDB Yapılandırması", "en": "MariaDB Configuration"],
        "wiz.g.mariadb.sub": ["tr": "İlk çalıştırma + root@localhost TCP erişimi", "en": "First run + root@localhost TCP access"],
        "wiz.g.pma":       ["tr": "phpMyAdmin Yapılandırması", "en": "phpMyAdmin Configuration"],
        "wiz.g.pma.sub":   ["tr": "Apache include ve config.inc.php", "en": "Apache include and config.inc.php"],
        "wiz.g.nginx":     ["tr": "Nginx Yapılandırması", "en": "Nginx Configuration"],
        "wiz.g.nginx.sub": ["tr": "nginx.conf sıfırdan yaz — sites-available/ ve localhost :8080/:8443", "en": "Rewrite nginx.conf from scratch — sites-available/ and localhost :8080/:8443"],
        "wiz.g.nginx2":     ["tr": "Nginx localhost SSL", "en": "Nginx localhost SSL"],
        "wiz.g.nginx2.sub": ["tr": "nginx.conf'a HTTPS :8443 bloğu ekle — localhost SSL sertifikası gerekli", "en": "Add an HTTPS :8443 block to nginx.conf — localhost SSL certificate required"],

        // Karşılama özellik satırları
        "wiz.feat.langs":  ["tr": "PHP, Node.js, Python, .NET desteği", "en": "PHP, Node.js, Python, .NET support"],
        "wiz.feat.ssl":    ["tr": "Otomatik SSL sertifikaları (mkcert)", "en": "Automatic SSL certificates (mkcert)"],
        "wiz.feat.mgmt":   ["tr": "Apache, MariaDB, Redis yönetimi", "en": "Apache, MariaDB, Redis management"],

        // Paket açıklamaları
        "wiz.pkgd.homebrew": ["tr": "macOS paket yöneticisi", "en": "macOS package manager"],
        "wiz.pkgd.apache":   ["tr": "Web sunucusu", "en": "Web server"],
        "wiz.pkgd.mkcert":   ["tr": "Local SSL sertifika aracı", "en": "Local SSL certificate tool"],

        // Paket durumu / rozetler
        "wiz.checking":    ["tr": "Paketler kontrol ediliyor...", "en": "Checking packages..."],
        "wiz.recheck":     ["tr": "Yeniden Kontrol Et", "en": "Re-check"],
        "wiz.required":    ["tr": "Zorunlu", "en": "Required"],
        "wiz.install":     ["tr": "Kur", "en": "Install"],
        "wiz.st.checking": ["tr": "Kontrol...", "en": "Checking..."],
        "wiz.st.installed": ["tr": "Kurulu ✓", "en": "Installed ✓"],
        "wiz.st.notInstalled": ["tr": "Kurulu değil", "en": "Not installed"],
        "wiz.st.installing": ["tr": "Kuruluyor...", "en": "Installing..."],
        "wiz.st.error":    ["tr": "Hata", "en": "Error"],
        "wiz.checkingShort": ["tr": "Kontrol ediliyor...", "en": "Checking..."],
        "wiz.homebrewTitle": ["tr": "Homebrew Kurulumu", "en": "Homebrew Installation"],

        // Sonraki adımlar
        "wiz.next1":       ["tr": "localhost ve phpMyAdmin erişimini test edin", "en": "Test localhost and phpMyAdmin access"],
        "wiz.next2":       ["tr": "İlk domain'inizi ekleyin", "en": "Add your first domain"],

        // Yapılandırma kontrol maddeleri (başlıklar)
        "wiz.i.httpd-conf":     ["tr": "httpd.conf erişilebilir", "en": "httpd.conf accessible"],
        "wiz.i.listen-80":      ["tr": "Apache HTTP portu 80", "en": "Apache HTTP port 80"],
        "wiz.i.server-name":    ["tr": "ServerName localhost:80 olarak ayarlı", "en": "ServerName set to localhost:80"],
        "wiz.i.server-admin":   ["tr": "ServerAdmin admin@localhost olarak ayarlı", "en": "ServerAdmin set to admin@localhost"],
        "wiz.i.include-vhosts": ["tr": "VirtualHosts include eklendi", "en": "VirtualHosts include added"],
        "wiz.i.module-ssl":     ["tr": "SSL modülü aktif", "en": "SSL module enabled"],
        "wiz.i.module-http2":   ["tr": "HTTP/2 modülü aktif", "en": "HTTP/2 module enabled"],
        "wiz.i.module-proxy":   ["tr": "Proxy modülü aktif", "en": "Proxy module enabled"],
        "wiz.i.module-proxy-fcgi": ["tr": "PHP-FPM modülü aktif", "en": "PHP-FPM module enabled"],
        "wiz.i.module-rewrite": ["tr": "Rewrite modülü aktif", "en": "Rewrite module enabled"],
        "wiz.i.module-vhost-alias": ["tr": "VHost Alias modülü aktif", "en": "VHost Alias module enabled"],
        "wiz.i.module-proxy-http": ["tr": "HTTP proxy modülü aktif", "en": "HTTP proxy module enabled"],
        "wiz.i.module-proxy-wstunnel": ["tr": "WebSocket modülü aktif", "en": "WebSocket module enabled"],
        "wiz.i.module-headers": ["tr": "Headers modülü aktif", "en": "Headers module enabled"],
        "wiz.i.module-socache": ["tr": "SSL cache modülü aktif", "en": "SSL cache module enabled"],
        "wiz.i.php83-www-conf": ["tr": "PHP 8.3 www.conf erişilebilir", "en": "PHP 8.3 www.conf accessible"],
        "wiz.i.php83-listen":   ["tr": "PHP-FPM portu 9083 olarak ayarlı", "en": "PHP-FPM port set to 9083"],
        "wiz.i.php83-user":     ["tr": "PHP-FPM kullanıcı ayarı mevcut", "en": "PHP-FPM user settings present"],
        "wiz.i.localhost-files": ["tr": "localhost yayın klasörü hazır", "en": "localhost web root ready"],
        "wiz.i.localhost-main":  ["tr": "Ana DocumentRoot, Directory, DirectoryIndex ve PHP 8.3 eşlemesi hazır", "en": "Main DocumentRoot, Directory, DirectoryIndex and PHP 8.3 mapping ready"],
        "wiz.i.localhost-ssl":   ["tr": "mkcert ile localhost sertifikası üretildi", "en": "localhost certificate generated with mkcert"],
        "wiz.i.localhost-https": ["tr": "localhost için HTTPS tanımı hazır", "en": "HTTPS definition ready for localhost"],
        "wiz.i.mkcert-installed": ["tr": "mkcert kurulu", "en": "mkcert installed"],
        "wiz.i.mkcert-ca":       ["tr": "CA oluşturulmuş", "en": "CA created"],
        "wiz.i.mkcert-trusted":  ["tr": "CA güvenilir", "en": "CA trusted"],
        "wiz.i.mariadb-running": ["tr": "MariaDB çalıştırıldı", "en": "MariaDB started"],
        "wiz.i.mariadb-root-tcp": ["tr": "root TCP üzerinden parolasız bağlanabiliyor", "en": "root can connect over TCP without a password"],
        "wiz.i.mariadb-test-db": ["tr": "Boş test veritabanı yok", "en": "No empty test database"],
        "wiz.d.mariadb-test-db": ["tr": "Kurulumla gelen test veritabanı boşsa silinir, doluysa dokunulmaz", "en": "The test database created by the installer is removed if empty and left alone if not"],
        "wiz.i.pma-conf-file":   ["tr": "extra/phpmyadmin.conf oluşturuldu", "en": "extra/phpmyadmin.conf created"],
        "wiz.i.pma-httpd-include": ["tr": "httpd.conf IncludeOptional eklendi", "en": "httpd.conf IncludeOptional added"],
        "wiz.i.pma-config-file": ["tr": "config.inc.php yapılandırıldı", "en": "config.inc.php configured"],
        "wiz.i.nginx-conf":      ["tr": "nginx.conf erişilebilir", "en": "nginx.conf accessible"],
        "wiz.i.nginx-sites-dir": ["tr": "sites-available/ dizini mevcut", "en": "sites-available/ directory exists"],
        "wiz.i.nginx-rewritten": ["tr": "nginx.conf yeniden yazıldı", "en": "nginx.conf rewritten"],
        "wiz.i.nginx-localhost-http": ["tr": "localhost HTTP :8080 bloğu tanımlı", "en": "localhost HTTP :8080 block defined"],
        "wiz.i.nginx-localhost-cert": ["tr": "localhost SSL sertifikası mevcut", "en": "localhost SSL certificate exists"],
        "wiz.i.nginx-localhost-https": ["tr": "localhost HTTPS :8443 bloğu tanımlı", "en": "localhost HTTPS :8443 block defined"],
        "db.restore.warn": ["tr": "⚠️ Hedef veritabanı yoksa oluşturulur; varsa döküm MEVCUT verinin üzerine uygulanır.", "en": "⚠️ The target database is created if missing; if it exists, the dump is applied over EXISTING data."],

        // ═══════════════════════════════════════════════════════════════════
        //  KONSOL LOG ANAHTARLARI — log.backup.*
        //  Bunların ASIL yeri Core/L10nLog.swift'teki log.backup.* bölümüdür.
        //  `L10n.logEntry(for:)` arama zincirinin SONUNDA bu katalogu da taradığı
        //  için buradan da çözülürler; o dosya bu değişikliğe kapalı olduğundan
        //  geçici olarak burada duruyorlar. Taşınırken AYNI ANAHTARIN iki
        //  katalogda birden bulunmamasına dikkat: arama sırası yanlış metni seçer.
        // ═══════════════════════════════════════════════════════════════════

        // Geri yükleme öncesi güvenlik yedeği (%@ = yedeğin tarih damgası)
        "log.backup.preRestoreSaved":
            ["tr": "Geri yükleme öncesi mevcut durum yedeklendi — geri dönmek isterseniz: %@",
             "en": "Current state backed up before restoring — to come back, use: %@"],
        "log.backup.preRestoreFailed":
            ["tr": "⚠️ Geri yükleme öncesi güvenlik yedeği ALINAMADI — bu işlem geri alınamayabilir",
             "en": "⚠️ Could NOT create a safety backup before restoring — this operation may be irreversible"],

        // Yetim vhost/nginx yapılandırması temizliği
        "log.backup.orphanSkipped":
            ["tr": "Alan adı listesi okunamadı — yetim vhost temizliği atlandı",
             "en": "Could not read the domain list — orphaned vhost cleanup skipped"],
        // %@1 = tür etiketi (@log.backup.label*), %@2 = dosya adı
        // %@1 = dosya adı, %@2 = engelin adı
        "log.backup.orphanHeldLive":
            ["tr": "%@ KORUNDU — bu alan adı için canlı bir %@ var. Vhost silinseydi herkese açık adres varsayılan siteyi yayınlamaya başlardı; önce Servisler sekmesinden durdurun.",
             "en": "%@ was KEPT — a live %@ exists for this domain. Removing the vhost would leave the public address serving the default site; stop it from the Services tab first."],
        "log.backup.orphanRemoved":
            ["tr": "Yetim %@ yapılandırması kaldırıldı: %@",
             "en": "Removed orphaned %@ config: %@"],
        "log.backup.orphanRemoveFailed":
            ["tr": "Yetim yapılandırma kaldırılamadı: %@",
             "en": "Could not remove orphaned config: %@"],
        "log.backup.orphanNone":
            ["tr": "Yetim vhost bulunamadı — yapılandırmalar alan adı listesiyle uyumlu",
             "en": "No orphaned vhosts found — configs match the domain list"],
        // %@ = kaldırılan dosya sayısı
        "log.backup.orphanReloadHint":
            ["tr": "%@ yetim yapılandırma kaldırıldı — değişikliğin geçerli olması için Apache/Nginx'i yeniden başlatın",
             "en": "Removed %@ orphaned config(s) — restart Apache/Nginx for this to take effect"],

        // Silme
        "log.backup.trashed":
            ["tr": "Yedek Çöp Kutusu'na taşındı: %@",
             "en": "Backup moved to the Trash: %@"],
        // %@1 = yedek adı, %@2 = hata açıklaması
        "log.backup.deleteFailed":
            ["tr": "Yedek silinemedi: %@ — %@",
             "en": "Could not delete backup: %@ — %@"],

        // İçe aktarma güvenliği
        // %@ = çözülemeyen kayıt sayısı
        "log.backup.importInvalidRecords":
            ["tr": "İçe aktarma iptal edildi: dosyadaki %@ kayıt çözülemedi — mevcut alan adları korundu",
             "en": "Import cancelled: %@ record(s) in the file could not be decoded — your existing domains were kept"],
        "log.backup.importEmpty":
            ["tr": "İçe aktarma iptal edildi: dosyada hiç alan adı yok — mevcut alan adları korundu",
             "en": "Import cancelled: the file contains no domains — your existing domains were kept"],
        "log.backup.importCancelled":
            ["tr": "İçe aktarma kullanıcı tarafından iptal edildi",
             "en": "Import cancelled by the user"],
        // %@ = güvenlik yedeğinin dosya adı
        "log.backup.importSafetyBackup":
            ["tr": "İçe aktarmadan önce mevcut liste yedeklendi: %@",
             "en": "Current list backed up before importing: %@"],
        "log.backup.importSafetyFailed":
            ["tr": "İçe aktarma iptal edildi: mevcut domains.json yedeklenemedi — üzerine yazılmadı",
             "en": "Import cancelled: could not back up the current domains.json — nothing was overwritten"],
        // %@ = hedef dosya yolu
        "log.backup.importWriteFailed":
            ["tr": "İçe aktarma başarısız: dosya yazılamadı — %@",
             "en": "Import failed: could not write the file — %@"],
    ]
}
