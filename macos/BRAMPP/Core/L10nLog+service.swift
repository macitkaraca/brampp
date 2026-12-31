import Foundation

// ═══════════════════════════════════════════════════════════════════════════
//  log.svc.* — SERVİS KONSOL SATIRLARI (Managers/ServiceManager.swift)
// ═══════════════════════════════════════════════════════════════════════════
//  Kurallar ve çağrı biçimi: Core/L10nLog.swift dosyasının başındaki blok.
//  Bu sözlük `L10n.logEntry(for:)` tarafından ana log katalogundan ÖNCE taranır.
//
//  DİKKAT: Swift sözlük değişmezinde AYNI anahtar iki kez geçerse uygulama
//  ÇALIŞMA ZAMANINDA ÇÖKER. Yeni anahtar eklemeden önce grep ile denetleyin.
// ═══════════════════════════════════════════════════════════════════════════

extension L10n {

    /// ServiceManager'ın konsol satırları: anahtar → [dilKodu: metin].
    static let logCatalog_service: [String: [String: String]] = [

        // ── Durum kontrolü ──────────────────────────────────────────────────
        // %@ = toplam paket, %@ = yönetilen paket
        // %@ = php.ini yolu
        // %@ = uzantı adı
        // %@ = süren işin başlığı
        "log.db.myCnfNoChange":
            ["tr": "Değişen ayar yok — my.cnf'e dokunulmadı",
             "en": "Nothing changed — my.cnf was left alone"],
        // %@1 = PHP sürümü, %@2 = eski port, %@3 = yeni port
        "log.svc.phpPortReconciled":
            ["tr": "PHP %@ portu %@ → %@ olarak düzeltildi ve servis yeniden başlatıldı",
             "en": "PHP %@'s port was corrected from %@ to %@ and the service restarted"],
        "log.svc.phpPortFixedStopped":
            ["tr": "PHP %@ portu %@ → %@ olarak düzeltildi — servis durmuş, başlatıldığında geçerli olur",
             "en": "PHP %@'s port was corrected from %@ to %@ — the service is stopped, it takes effect when you start it"],
        "log.svc.phpPortFixFailed":
            ["tr": "❌ PHP %@ için www.conf yazılamadı — port düzeltilemedi",
             "en": "❌ Could not write www.conf for PHP %@ — the port was not corrected"],
        // %@1 = PHP sürümü, %@2 = yeni port
        "log.svc.phpPortRestartFailed":
            ["tr": "❌ PHP %@ www.conf'ta %@ portuna alındı ama servis yeniden başlatılamadı — süreç hâlâ eski portta, siteler 502 dönebilir",
             "en": "❌ PHP %@ was moved to port %@ in www.conf but the service could not be restarted — the process is still on the old port and sites may return 502"],
        "log.svc.installBusy":
            ["tr": "Bir işlem zaten sürüyor (%@) — ikincisi başlatılmadı",
             "en": "An operation is already running (%@) — a second one was not started"],
        "log.php.installBusy":
            ["tr": "%@ için kurulum zaten sürüyor — ikinci kurulum başlatılmadı",
             "en": "An install is already running for %@ — a second one was not started"],
        "log.php.iniBackupFailed":
            ["tr": "❌ php.ini yedeği alınamadı (%@) — değişiklik YAPILMADI",
             "en": "❌ Could not back up php.ini (%@) — nothing was changed"],
        "log.brew.checked":
            ["tr": "Homebrew denetimi: %@ paket güncellenebilir (%@ tanesi BRAMPP'ın yönettiği)",
             "en": "Homebrew check: %@ packages can be upgraded (%@ of them managed by BRAMPP)"],
        // %@ = brew'un hatası
        "log.brew.checkFailed":
            ["tr": "Homebrew denetimi eksik kaldı, yeni sürümlerin hepsi görünmüyor olabilir: %@",
             "en": "The Homebrew check is incomplete, some new versions may not be shown: %@"],
        // %@ = paket listesi
        "log.brew.upgrading":
            ["tr": "$ brew upgrade %@", "en": "$ brew upgrade %@"],
        // %@ = paket listesi
        "log.brew.upgraded":
            ["tr": "✅ Güncellendi: %@", "en": "✅ Upgraded: %@"],
        // %@ = paket listesi
        "log.brew.upgradeFailed":
            ["tr": "❌ Güncelleme tamamlanamadı: %@ — ayrıntı güncelleme penceresinde",
             "en": "❌ Upgrade not completed: %@ — see the upgrade window for details"],
        "log.svc.statusChecking":
            ["tr": "Servis durumları kontrol ediliyor...",
             "en": "Checking service statuses…"],
        "log.svc.statusUpdated":
            ["tr": "Servis durumları güncellendi",
             "en": "Service statuses updated"],
        "log.svc.statusCheckingLight":
            ["tr": "Servis durumları kontrol ediliyor... (Hafif)",
             "en": "Checking service statuses… (light)"],
        "log.svc.statusUpdatedLight":
            ["tr": "Servis durumları güncellendi (Hafif)",
             "en": "Service statuses updated (light)"],
        // %@ = servis adı
        "log.svc.crashed":
            ["tr": "%@ beklenmedik şekilde durdu!",
             "en": "%@ stopped unexpectedly!"],

        // ── Bağımlılık / açılış ─────────────────────────────────────────────
        // %@ = servis adı
        "log.svc.cascadeStop":
            ["tr": "↳ %@ durduruluyor (web sunucusu kalmadı)",
             "en": "↳ Stopping %@ (no web server left running)"],
        "log.svc.allWebServersStopped":
            ["tr": "↳ Tüm web sunucuları durdu — domain backend prosesleri durduruluyor...",
             "en": "↳ All web servers stopped — shutting down domain backend processes…"],
        // %@ = servis adı
        "log.svc.startupLaunching":
            ["tr": "↳ açılışta başlatılıyor: %@",
             "en": "↳ Starting at launch: %@"],

        // ── Başlat / durdur / yeniden başlat ────────────────────────────────
        // NOT: fiil çekimi TR ve EN'de farklı kurulduğundan ARGÜMAN olarak
        // geçirilemez — her eylemin KENDİ anahtarı vardır (begin/done/failed +
        // Start|Stop|Restart). Anahtar adı ServiceManager.actionKeySuffix ile üretilir.
        // %@ = servis adı
        "log.svc.beginStart":
            ["tr": "%@ başlatılıyor...",
             "en": "Starting %@…"],
        "log.svc.beginStop":
            ["tr": "%@ durduruluyor...",
             "en": "Stopping %@…"],
        "log.svc.beginRestart":
            ["tr": "%@ yeniden başlatılıyor...",
             "en": "Restarting %@…"],
        "log.svc.doneStart":
            ["tr": "%@ — başlatma tamam",
             "en": "%@ — started"],
        "log.svc.doneStop":
            ["tr": "%@ — durdurma tamam",
             "en": "%@ — stopped"],
        "log.svc.doneRestart":
            ["tr": "%@ — yeniden başlatma tamam",
             "en": "%@ — restarted"],
        // %@1 = servis adı, %@2 = hata açıklaması
        "log.svc.failedStart":
            ["tr": "%@ — başlatma başarısız: %@",
             "en": "%@ — could not start: %@"],
        "log.svc.failedStop":
            ["tr": "%@ — durdurma başarısız: %@",
             "en": "%@ — could not stop: %@"],
        "log.svc.failedRestart":
            ["tr": "%@ — yeniden başlatma başarısız: %@",
             "en": "%@ — could not restart: %@"],

        // %@1 = servis adı, %@2 = port
        "log.svc.portInUse":
            ["tr": "%@ — Port :%@ zaten kullanılıyor! Başlatma iptal edildi.",
             "en": "%@ — port :%@ is already in use! Start cancelled."],
        // %@ = servis adı
        "log.svc.alreadyRunning":
            ["tr": "%@ — zaten çalışıyor",
             "en": "%@ — already running"],
        "log.svc.alreadyStopped":
            ["tr": "%@ — zaten durdurulmuş",
             "en": "%@ — already stopped"],
        // %@1 = servis adı, %@2 = port
        "log.svc.startedPortActive":
            ["tr": "%@ — başlatıldı (:%@ aktif)",
             "en": "%@ — started (:%@ is listening)"],
        // %@1 = servis adı, %@2 = beklenen saniye. Mesaj BEKLEME SÜRESİNİ söyler:
        // "yanıt vermiyor" tek başına kalıcı bir arıza gibi okunuyordu, oysa çoğu zaman
        // yalnızca doğrulama penceresinin dar olduğu anlamına geliyordu.
        // %@2 = sunucunun kendi hata satırı
        "log.svc.refusedRestart":
            ["tr": "%@ yeniden başlatılmadı, çalışmayı sürdürüyor. Durdurulsaydı geri açılamazdı: %@",
             "en": "%@ was not restarted and is still running. Once stopped, it could not have started again: %@"],
        "log.svc.refusedStart":
            ["tr": "%@ başlatılmadı, bu hâliyle açılamaz: %@",
             "en": "%@ was not started; it cannot run like this: %@"],
        "log.svc.abandoned":
            ["tr": "%@ başlatılmadı: bu arada durdurulması istendi",
             "en": "%@ was not started: a stop was requested meanwhile"],
        "log.svc.portsNotChanged":
            ["tr": "%@ portları değiştirilmedi, ayarı zaten hatalı: %@",
             "en": "The ports of %@ were not changed, its configuration already has an error: %@"],
        // %@1 = servis, %@2 = "6379 (redis-server)"
        "log.svc.notStartedByBrew":
            ["tr": "%@ durdurulamadı: onu Homebrew başlatmamış. Port :%@ hâlâ açık.",
             "en": "%@ was not stopped: Homebrew did not start it. Port :%@ is still open."],
        "log.svc.portTaken":
            ["tr": "%@ portları değiştirilmedi: %@ portunu başka bir program kullanıyor",
             "en": "The ports of %@ were not changed: another program is using port %@"],
        "log.svc.portsRolledBack":
            ["tr": "%@ yeni portları kabul etmedi, dosyalar eski hâline döndü: %@",
             "en": "%@ did not accept the new ports, every file was restored: %@"],
        "log.svc.startedPortSilent":
            ["tr": "%@ — brew başarılı ama port %@ saniyede açılmadı. Servis hâlâ açılıyor olabilir; birazdan Yenile deyin.",
             "en": "%@ — brew succeeded but the port did not open within %@s. The service may still be starting; refresh in a moment."],
        "log.svc.started":
            ["tr": "%@ başlatıldı",
             "en": "%@ started"],
        "log.svc.startedNoResponse":
            ["tr": "%@ başlatıldı ancak yanıt vermiyor",
             "en": "%@ started but is not responding"],
        "log.svc.autoStartForDomain":
            ["tr": "%@ durdurulmuş — domain için otomatik başlatılıyor...",
             "en": "%@ is stopped — starting it automatically for the domain…"],
        // %@1 = servis adı, %@2 = hata açıklaması
        "log.svc.autoStartFailed":
            ["tr": "%@ otomatik başlatılamadı: %@",
             "en": "Could not auto-start %@: %@"],
        // Bağımlılık kurulu değil — brew çağrılmadan önce elenir
        "log.svc.depNotInstalled":
            ["tr": "⚠️ %@ kurulu değil — başlatılamıyor (Servisler sekmesinden kurun)",
             "en": "⚠️ %@ is not installed — cannot start it (install it from the Services tab)"],
        "log.svc.depUnknown":
            ["tr": "⚠️ Bilinmeyen bağımlılık servisi: %@",
             "en": "⚠️ Unknown dependency service: %@"],

        // ── Toplu işlemler ──────────────────────────────────────────────────
        "log.svc.startAll":
            ["tr": "Tüm servisler başlatılıyor...",
             "en": "Starting all services…"],
        "log.svc.stopAll":
            ["tr": "Tüm servisler durduruluyor...",
             "en": "Stopping all services…"],
        // %@ = virgülle ayrılmış servis adları
        "log.svc.skipRunning":
            ["tr": "Zaten çalışıyor, atlanıyor: %@",
             "en": "Already running, skipping: %@"],
        // %@ = servis sayısı
        "log.svc.quitStopping":
            ["tr": "Çıkış: %@ servis durduruluyor...",
             "en": "Quitting: stopping %@ service(s)…"],
        // %@ = çalışan domain (PHP/Node yerel süreç) sayısı — brew servisi DEĞİL
        "log.svc.quitStoppingDomains":
            ["tr": "Çıkış: %@ domain süreci durduruluyor...",
             "en": "Quitting: stopping %@ domain process(es)…"],

        // ── Kurulum / kaldırma ──────────────────────────────────────────────
        // %@ = servis adı
        "log.svc.installing":
            ["tr": "%@ kuruluyor...",
             "en": "Installing %@…"],
        "log.svc.installed":
            ["tr": "%@ kuruldu",
             "en": "%@ installed"],
        // %@1 = servis adı, %@2 = hata açıklaması
        "log.svc.installFailed":
            ["tr": "%@ kurulamadı: %@",
             "en": "Could not install %@: %@"],
        // %@ = servis adı
        "log.svc.uninstalling":
            ["tr": "%@ kaldırılıyor...",
             "en": "Uninstalling %@…"],
        "log.svc.uninstalled":
            ["tr": "%@ kaldırıldı",
             "en": "%@ uninstalled"],
        // %@1 = servis adı, %@2 = hata açıklaması
        "log.svc.uninstallFailed":
            ["tr": "%@ kaldırılamadı: %@",
             "en": "Could not uninstall %@: %@"],
        // %@ = servis adı
        "log.svc.uninstallScriptFailed":
            ["tr": "%@ — kaldırma scripti oluşturulamadı",
             "en": "%@ — could not create the uninstall script"],
        // %@ = zaman aşımı (saniye)
        "log.svc.autoConfirmSent":
            ["tr": "Otomatik onay: 'y' gönderildi (%@sn zaman aşımı)",
             "en": "Auto-confirm: sent 'y' (%@s timeout)"],

        // ── PHP / varsayılan sürüm ──────────────────────────────────────────
        // %@ = PHP sürümü
        "log.svc.phpFpmNormalized":
            ["tr": "PHP %@ FPM ayarları uygulandı",
             "en": "PHP %@ FPM settings applied"],
        // %@ = port

        // ── Apache / Nginx yapılandırma dosyaları ───────────────────────────
        "log.svc.httpdConfMissing":
            ["tr": "httpd.conf bulunamadı — Apache kurulu mu?",
             "en": "httpd.conf not found — is Apache installed?"],
        "log.svc.httpdConfReadFailed":
            ["tr": "httpd.conf okunamadı",
             "en": "Could not read httpd.conf"],
        "log.svc.httpdConfWriteFailed":
            ["tr": "httpd.conf yazılamadı",
             "en": "Could not write httpd.conf"],
        "log.svc.httpdSslConfWriteFailed":
            ["tr": "httpd-ssl.conf yazılamadı",
             "en": "Could not write httpd-ssl.conf"],
        "log.svc.nginxConfMissing":
            ["tr": "nginx.conf bulunamadı",
             "en": "nginx.conf not found"],
        "log.svc.nginxConfReadFailed":
            ["tr": "nginx.conf okunamadı",
             "en": "Could not read nginx.conf"],
        "log.svc.nginxConfWriteFailed":
            ["tr": "nginx.conf yazılamadı",
             "en": "Could not write nginx.conf"],
        // %@ = SSL notu (@log.svc.nginxSslNote*)
        "log.svc.nginxMainConfigCreated":
            ["tr": "Nginx ana yapılandırması oluşturuldu%@",
             "en": "Nginx main configuration created%@"],
        "log.svc.nginxMainConfigWriteFailed":
            ["tr": "Nginx nginx.conf yazılamadı — yetersiz yetki?",
             "en": "Could not write nginx.conf — insufficient permissions?"],
        // ARGÜMAN olarak geçirilen SSL notları
        "log.svc.nginxSslNoteBoth":
            ["tr": " (HTTP :8080 + HTTPS :8443)",
             "en": " (HTTP :8080 + HTTPS :8443)"],
        "log.svc.nginxSslNoteHttpOnly":
            ["tr": " (HTTP :8080 — SSL henüz yok)",
             "en": " (HTTP :8080 — no SSL yet)"],
        // Yeniden başlatma ipuçları (birden çok yerde kullanılır)
        "log.svc.restartApacheHint":
            ["tr": "Apache'yi yeniden başlatın: Servisler → Apache → Yeniden Başlat",
             "en": "Restart Apache: Services → Apache → Restart"],
        "log.svc.restartNginxHint":
            ["tr": "Nginx'i yeniden başlatın: Servisler → Nginx → Yeniden Başlat",
             "en": "Restart Nginx: Services → Nginx → Restart"],
        "log.svc.restartWebServersHint":
            ["tr": "Web sunucularını yeniden başlatın (Apache/Nginx)",
             "en": "Restart the web servers (Apache/Nginx)"],

        // ── Port ayarları ───────────────────────────────────────────────────
        // %@ = port
        "log.svc.apacheHttpPortUpdated":
            ["tr": "HTTP portu güncellendi: :%@",
             "en": "HTTP port updated: :%@"],
        "log.svc.apacheHttpsPortUpdated":
            ["tr": "HTTPS portu güncellendi: :%@",
             "en": "HTTPS port updated: :%@"],
        // %@ = güncellenen vhost dosyası sayısı (yalnızca GERÇEKTEN yazılanlar sayılır)
        "log.svc.apacheVhostPortsUpdated":
            ["tr": "Apache vhost portları güncellendi (%@ dosya)",
             "en": "Apache vhost ports updated (%@ file(s))"],
        // Yamalanan config Apache'ye doğrulatılamadı: yarım yamalı bir yapılandırma
        // Apache'yi hiç başlatmaz, bu yüzden DOKUNULAN HER dosya eski hâline döner.
        // %@1 = HTTP portu, %@2 = HTTPS portu, %@3 = güncellenen dosya sayısı
        "log.svc.nginxPortsUpdated":
            ["tr": "Nginx portları güncellendi — HTTP :%@, HTTPS :%@ (%@ dosya)",
             "en": "Nginx ports updated — HTTP :%@, HTTPS :%@ (%@ file(s))"],
        "log.svc.nginxPortsNoFiles":
            ["tr": "Nginx port güncellemesi: değiştirilecek dosya bulunamadı",
             "en": "Nginx port update: no files found to change"],

        // ── phpMyAdmin ──────────────────────────────────────────────────────
        "log.svc.pmaInstalling":
            ["tr": "phpMyAdmin kuruluyor...",
             "en": "Installing phpMyAdmin…"],
        "log.svc.pmaInstalled":
            ["tr": "phpMyAdmin kuruldu",
             "en": "phpMyAdmin installed"],
        // %@ = hata açıklaması
        "log.svc.pmaInstallFailed":
            ["tr": "phpMyAdmin kurulamadı: %@",
             "en": "Could not install phpMyAdmin: %@"],
        "log.svc.pmaApacheConfiguring":
            ["tr": "🔧 phpMyAdmin Apache yapılandırması oluşturuluyor...",
             "en": "🔧 Creating the phpMyAdmin Apache configuration…"],
        "log.svc.pmaConfCreated":
            ["tr": "✅ extra/phpmyadmin.conf oluşturuldu",
             "en": "✅ extra/phpmyadmin.conf created"],
        "log.svc.pmaConfWriteFailed":
            ["tr": "❌ extra/phpmyadmin.conf yazılamadı",
             "en": "❌ Could not write extra/phpmyadmin.conf"],
        "log.svc.pmaIncludeAdded":
            ["tr": "✅ httpd.conf — IncludeOptional eklendi",
             "en": "✅ httpd.conf — IncludeOptional added"],
        "log.svc.pmaIncludeFailed":
            ["tr": "❌ httpd.conf — include eklenemedi",
             "en": "❌ httpd.conf — could not add the include"],
        "log.svc.pmaAppConfigUpdated":
            ["tr": "✅ phpmyadmin.config.inc.php güncellendi",
             "en": "✅ phpmyadmin.config.inc.php updated"],
        "log.svc.pmaAppConfigFailed":
            ["tr": "❌ phpmyadmin.config.inc.php yazılamadı",
             "en": "❌ Could not write phpmyadmin.config.inc.php"],

        // ── MariaDB root yapılandırması ─────────────────────────────────────
        "log.svc.mariadbRootConfiguring":
            ["tr": "🔧 MariaDB root@localhost yapılandırılıyor...",
             "en": "🔧 Configuring MariaDB root@localhost…"],
        "log.svc.mariadbTempStarting":
            ["tr": "MariaDB çalışmıyor — geçici olarak başlatılıyor...",
             "en": "MariaDB is not running — starting it temporarily…"],
        "log.svc.mariadbStartFailed":
            ["tr": "MariaDB başlatılamadı",
             "en": "Could not start MariaDB"],
        "log.svc.mariadbStarted":
            ["tr": "MariaDB başlatıldı",
             "en": "MariaDB started"],
        "log.svc.mariadbRootConfiguredTCP":
            ["tr": "MariaDB root@localhost parolasız girişe ayarlandı",
             "en": "MariaDB root@localhost now signs in without a password"],
        "log.svc.mariadbRootPasswordKept":
            ["tr": "MariaDB root'un parolası var, dokunulmadı — phpMyAdmin'e bu parolayla girebilirsiniz",
             "en": "MariaDB root has a password and was left as is — sign in to phpMyAdmin with that password"],
        // %@ = hata açıklaması
        "log.svc.mariadbRootConfigureFailed":
            ["tr": "MariaDB root@localhost yapılandırılamadı: %@",
             "en": "Could not configure MariaDB root@localhost: %@"],
        "log.svc.mariadbTempStopped":
            ["tr": "MariaDB durduruldu (geçici başlatılmıştı)",
             "en": "MariaDB stopped (it had been started temporarily)"],

        // %@ = hata açıklaması
        // %@ = port
        // %@ = brew çıktısı
        // %@ = hedef yol
        // %@ = hata açıklaması

        // ── Adminer ─────────────────────────────────────────────────────────
        "log.svc.adminerNeedsPhp":
            ["tr": "Adminer için önce bir PHP sürümü kurun (Servisler sekmesi)",
             "en": "Install a PHP version first for Adminer (Services tab)"],
        "log.svc.adminerInstalling":
            ["tr": "Adminer kuruluyor...",
             "en": "Installing Adminer…"],
        "log.svc.adminerDownloadFailed":
            ["tr": "Adminer indirilemedi",
             "en": "Could not download Adminer"],
        "log.svc.adminerInstalled":
            ["tr": "Adminer kuruldu — localhost/adminer",
             "en": "Adminer installed — localhost/adminer"],
        "log.svc.adminerWebServerConfigFailed":
            ["tr": "Adminer dosyası hazır ama Apache/Nginx yapılandırılamadı — Ayarla düğmesini deneyin",
             "en": "The Adminer file is ready but Apache/Nginx could not be configured — try the Configure button"],
        "log.svc.adminerConfCreated":
            ["tr": "✅ extra/adminer.conf oluşturuldu",
             "en": "✅ extra/adminer.conf created"],
        "log.svc.adminerConfWriteFailed":
            ["tr": "❌ extra/adminer.conf yazılamadı",
             "en": "❌ Could not write extra/adminer.conf"],
        "log.svc.adminerIncludeAdded":
            ["tr": "✅ httpd.conf include eklendi",
             "en": "✅ httpd.conf include added"],
        "log.svc.adminerIncludeFailed":
            ["tr": "❌ httpd.conf güncellenemedi",
             "en": "❌ Could not update httpd.conf"],
        "log.svc.adminerNginxBlockAdded":
            ["tr": "✅ nginx.conf güncellendi — Adminer location bloğu eklendi",
             "en": "✅ nginx.conf updated — Adminer location block added"],
        "log.svc.adminerUninstalling":
            ["tr": "Adminer kaldırılıyor...",
             "en": "Uninstalling Adminer…"],
        "log.svc.adminerUninstalled":
            ["tr": "Adminer kaldırıldı (dosya + Apache + Nginx yapılandırmaları)",
             "en": "Adminer uninstalled (file plus Apache and Nginx configurations)"],

        // ── PostgreSQL ──────────────────────────────────────────────────────
        // %@1 = PG sürümü, %@2 = port
        "log.svc.pgPortConfigured":
            ["tr": "PostgreSQL %@ — port %@ olarak yapılandırıldı",
             "en": "PostgreSQL %@ — configured to use port %@"],
        // %@ = PG sürümü
        "log.svc.pgInitialConfigStarted":
            ["tr": "PostgreSQL %@ başlangıç yapılandırması başlatıldı",
             "en": "PostgreSQL %@ initial configuration started"],
        "log.svc.pgStartFailed":
            ["tr": "PostgreSQL %@ başlatılamadı",
             "en": "Could not start PostgreSQL %@"],
        "log.svc.pgInitialConfigDone":
            ["tr": "PostgreSQL %@ — postgres/boş şifre, test DB oluşturuldu",
             "en": "PostgreSQL %@ — user postgres with an empty password, test database created"],
    ]
}
