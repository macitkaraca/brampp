import Foundation

/// VHost / Server-block ve örnek dosya şablonları
struct VHostTemplates {

    // MARK: - Dispatcher

    static func generate(for domain: Domain) -> String {
        switch domain.webServer {
        case .apache: return generateApache(for: domain)
        case .nginx:  return generateNginx(for: domain)
        }
    }

    // MARK: - Ortak Kurallar

    /// Bütün Apache sitelerine geçen kurallar (`PathConfig.apacheRules`). Sitelerin kendi dosyalarına yazılmaz:
    /// elle düzenlenmiş ve eski sürümle yazılmış siteler de korunsun.
    static let apacheRules = """
        # Bütün siteler için ortak kurallar. BRAMPP bu dosyayı kendisi yazar, elle eklenen satır kalmaz.

        # .env, .git gibi gizli dosyalar açılmaz. Projenin .htaccess dosyası bunu geri alamaz.
        # .well-known sertifika doğrulaması, .tmb ise elFinder'ın küçük resimleri içindir.
        RedirectMatch 404 "/\\.(?!(well-known|tmb)(/|$))"
        # Ters vekilde yukarıdaki kural çalışmaz. Liste dar: geliştirme sunucuları /node_modules/.vite/ gibi yollar kullanır.
        <LocationMatch "(?i)/\\.(env(\\.[^/]*)?|git|svn|hg)(/|$)">
            Redirect 404
        </LocationMatch>

        # Uzun süren istek (içe aktarma, hata ayıklama) 60 saniyede kesilmesin
        ProxyTimeout 3600

        # Açık WebSocket bağlantıları her yeniden yüklemede eski süreci yaşatır; varsayılan 16 süreç dolunca Apache durur
        <IfModule mpm_event_module>
            ServerLimit 64
        </IfModule>

        """

    /// Parolayla paylaşılan siteler. Yalnızca tünelden gelene sorulur: cloudflared `Cf-Ray` başlığını ekler, ziyaretçi
    /// onu kaldıramaz.
    ///
    /// Apache'de kuralı gevşetebilecek her şey denenmiştir:
    /// - `<Location>` içinde durur: .htaccess'teki `<If>` blokları sunucudaki `<If>`den SONRA işlenir ve
    ///   `Require all granted` ile parolayı kaldırırdı.
    /// - `AuthMerging And` olmadan phpMyAdmin ve Adminer'in "yalnızca bu Mac" kuralının YERİNE geçer, onları tünele açar.
    /// - `Satisfy All` olmadan eski bir .htaccess'teki `Satisfy Any` parolayı kaldırır.
    /// - `ErrorDocument` olmadan .htaccess'teki hata sayfası, istenen sayfanın içeriğini parolasız gösterir.
    /// - Parola dosyası site KLASÖRÜNE bağlanır: kendi .htaccess parolası olan alt klasör kendi parolasıyla açılır,
    ///   misafirinkiyle değil. `/`: vhost'a elle eklenmiş bir `Alias` site klasörünün dışındadır, doğru parolayla da 500
    ///   verirdi. Aynısı `<Proxy "*">` ile YAPILMAZ: `Require`ı olmayan her ters vekil sitesi 500 vermeye başlar.
    ///   Bedeli: aynı klasördeki iki site ayrı parolayla paylaşılamaz (`ShareRule.clashes`). Klasörü başka bir sitenin
    ///   içinde olan site de paylaşılıyorsa üstteki sitenin o alt klasörü onun parolasını ister; `Alias` da öyle.
    ///
    /// Apache parolayı uygulamaya iletmez; `RequestHeader` ile silmek PHP'de iç yönlendirmeyi de parolasız bırakırdı.
    static func shareRules(_ server: WebServer, _ rules: [ShareRule]) -> String {
        guard server == .apache else {
            let names = rules.map { NSRegularExpression.escapedPattern(for: $0.domain.name) }
            return """
            map "$host:$http_cf_ray$http_x_forwarded_for" $brampp_share {
                default off;
            \(zip(rules, names).map { "    \"~*^\($1):.\" \"\($0.domain.name)\";" }.joined(separator: "\n"))
            }
            map $host $brampp_share_file {
                default "";
            \(rules.map { "    \($0.domain.name) \"\($0.file)\";" }.joined(separator: "\n"))
            }
            auth_basic           $brampp_share;
            auth_basic_user_file $brampp_share_file;

            """
        }
        return rules.map { rule in
            let isProxied = TunnelManager.appPlatforms.contains(rule.domain.platform)
            let auth = """
            AuthType Basic
                AuthName "\(rule.domain.name)"
                AuthUserFile "\(rule.file)"
            """
            return """
            \(isProxied ? "" : ["/", rule.domain.sitePath].map { "<Directory \"\($0)\">\n    \(auth)\n</Directory>\n" }.joined())<Location "/">
            <If "%{HTTP_HOST} =~ m#^\(NSRegularExpression.escapedPattern(for: rule.domain.name))\\.?(:[0-9]+)?$#i && (-n %{HTTP:Cf-Ray} || -n %{HTTP:X-Forwarded-For})">
                \(isProxied ? auth + "\n    " : "")AuthMerging And
                <IfModule mod_access_compat.c>
                    Satisfy All
                </IfModule>
                Require valid-user
                ErrorDocument 401 default
                ErrorDocument 403 default
                \(isProxied ? "RequestHeader unset Authorization"
                    : "ProxyFCGISetEnvIf \"true\" !HTTP_AUTHORIZATION\n    ProxyFCGISetEnvIf \"true\" !REDIRECT_HTTP_AUTHORIZATION")
            </If>
            </Location>

            """
        }.joined()
    }

    /// İçerik sunan http ve https bloklarının ikisine de girer.
    private static func apacheOptions(_ d: Domain) -> String {
        var s = ""
        if d.noBrowserCache {
            s += """


                # Tarayıcı önbelleği kapalı (sitenin kendi Cache-Control başlığının da yerine geçer)
                <Location "/">
                    Header unset Cache-Control
                    Header unset Expires
                    Header always unset Expires
                    Header always unset Pragma
                    Header always set Cache-Control "no-store"
                </Location>
            """
        }
        if !d.listsDirectories {
            s += """


                # Klasör listelenmez (.htaccess içindeki Options +Indexes bunu geri açamaz)
                <Location "/">
                    Options -Indexes
                </Location>
            """
        }
        return s
    }

    /// Yalnızca https bloğuna: tarayıcılar HTTP/2'yi şifresiz kullanmaz. `prefork` kipinde etkisiz ama zararsızdır.
    private static func apacheHTTP2(_ d: Domain) -> String {
        d.http2Enabled ? "\n    Protocols h2 http/1.1" : ""
    }

    /// Server düzeyine yazılır: konum içindeki tek bir `add_header`, buradakilerin hepsini düşürür.
    private static func nginxOptions(_ d: Domain, upstream: String) -> String {
        guard d.noBrowserCache else { return "" }
        return """


            # Tarayıcı önbelleği kapalı
            \(upstream)_hide_header Cache-Control;
            \(upstream)_hide_header Expires;
            \(upstream)_hide_header Pragma;
            add_header Cache-Control "no-store" always;
        """
    }

    /// gRPC HTTP/2'yi ZORUNLU kılar: duyurulmazsa gRPC/TLS sessizce çalışmaz.
    private static func nginxHTTP2(_ d: Domain) -> String {
        d.http2Enabled || d.grpcEnabled ? "\n    http2           on;" : ""
    }

    /// Bu dosyayı 2.07 ya da öncesi mi yazmış? Yeni kurallar sitenin kendi dosyasındaysa ancak yeniden yazılınca gelir.
    static func isOutdated(_ config: String, _ server: WebServer) -> Bool {
        server == .nginx ? !config.contains("{ return 404; }") : config.contains("RequestHeader set X-Forwarded-Host") || config.contains("LimitRequestBody ")
    }

    /// `.php` konumundan ÖNCE yazılmalı: Nginx ilk eşleşen düzenli ifadeyi kullanır, `/.git/x.php` çalışırdı.
    private static let nginxHidden = """

        # .env, .git gibi gizli dosyalar açılmaz
        location ~ /\\.(?!(?:well-known|tmb)(?:/|$)) { return 404; }
    """

    // MARK: - Apache Dispatcher

    private static func generateApache(for domain: Domain) -> String {
        switch domain.platform {
        case .php:
            return apachePHP(domain: domain)
        case .nodejs:
            return apacheProxy(domain: domain, port: domain.port ?? 3001)
        case .python:
            return apacheProxy(domain: domain, port: domain.port ?? 8001)
        case .dotnet:
            return apacheProxy(domain: domain, port: domain.port ?? 5001)
        case .static_:
            return apacheStatic(domain: domain)
        }
    }

    // MARK: - Nginx Dispatcher

    private static func generateNginx(for domain: Domain) -> String {
        switch domain.platform {
        case .php:
            return nginxPHP(domain: domain)
        case .nodejs:
            return nginxProxy(domain: domain, port: domain.port ?? 3001)
        case .python:
            return nginxProxy(domain: domain, port: domain.port ?? 8001)
        case .dotnet:
            return nginxProxy(domain: domain, port: domain.port ?? 5001)
        case .static_:
            return nginxStatic(domain: domain)
        }
    }

    // MARK: - Apache: PHP VHost

    private static func apachePHP(domain: Domain) -> String {
        let port     = (domain.phpVersion ?? .standard).port
        let handler  = PHPSitePools.socket(for: domain).map { "proxy:unix:\($0)|fcgi://localhost" } ?? "proxy:fcgi://127.0.0.1:\(port)"
        let options  = apacheOptions(domain)
        let certPath = sslCertPath(for: domain.name)
        let keyPath  = sslKeyPath(for: domain.name)
        let redirect = domain.redirectHTTPToHTTPS && domain.sslEnabled
        // Apache'nin GÜNCEL portları — kullanıcı portu değiştirdiyse vhost da uymalı
        let httpPort    = WebServerPorts.apacheHTTP()
        let httpsPort   = WebServerPorts.apacheHTTPS()
        let httpsSuffix = WebServerPorts.portSuffix(httpsPort, https: true)

        let httpBlock: String
        if redirect {
            httpBlock = """
            # HTTP → HTTPS Yönlendirme
            <VirtualHost *:\(httpPort)>
                ServerName \(domain.name)
                Redirect permanent / https://\(domain.name)\(httpsSuffix)/
            </VirtualHost>
            """
        } else {
            httpBlock = """
            # HTTP (\(httpPort)) — Yönlendirme yok, içerik servis edilir
            <VirtualHost *:\(httpPort)>
                ServerName \(domain.name)
                DocumentRoot "\(domain.documentRoot)"

                <FilesMatch \\.php$>
                    SetHandler "\(handler)"
                </FilesMatch>

                <Directory "\(domain.documentRoot)">
                    Options Indexes FollowSymLinks
                    AllowOverride All
                    Require all granted
                    DirectoryIndex index.php index.html
                </Directory>\(options)

                ErrorLog "\(PathConfig.httpdLogs)/\(domain.name)-error.log"
                CustomLog "\(PathConfig.httpdLogs)/\(domain.name)-access.log" combined
            </VirtualHost>
            """
        }

        // HTTPS bloğu YALNIZCA SSL açıksa üretilir — aksi halde var olmayan sertifika
        // yolu Apache configtest'i çökertir ve TÜM domainler erişilemez olur.
        let httpsBlock = domain.sslEnabled ? """


        # HTTPS
        <VirtualHost *:\(httpsPort)>
            ServerName \(domain.name)
            DocumentRoot "\(domain.documentRoot)"

            # SSL
            SSLEngine on
            SSLCertificateFile "\(certPath)"
            SSLCertificateKeyFile "\(keyPath)"\(apacheHTTP2(domain))

            # PHP-FPM
            <FilesMatch \\.php$>
                SetHandler "\(handler)"
            </FilesMatch>

            # Directory
            <Directory "\(domain.documentRoot)">
                Options Indexes FollowSymLinks
                AllowOverride All
                Require all granted
                DirectoryIndex index.php index.html
            </Directory>\(options)

            # Logging
            ErrorLog "\(PathConfig.httpdLogs)/\(domain.name)-error.log"
            CustomLog "\(PathConfig.httpdLogs)/\(domain.name)-access.log" combined
        </VirtualHost>
        """ : ""

        return """
        # ═══════════════════════════════════════════════════════════════════
        # Domain: \(domain.name)
        # Platform: PHP \((domain.phpVersion ?? .standard).rawValue) · Apache
        # SSL: \(domain.sslEnabled ? "Açık" : "Kapalı")
        # Created: \(dateString())
        # ═══════════════════════════════════════════════════════════════════

        \(httpBlock)\(httpsBlock)
        """
    }

    // MARK: - Apache: Reverse Proxy VHost (Node.js, Python, .NET)

    private static func apacheProxy(domain: Domain, port: Int) -> String {
        let certPath     = sslCertPath(for: domain.name)
        let keyPath      = sslKeyPath(for: domain.name)
        let platformName = domain.platform.displayName
        let redirect     = domain.redirectHTTPToHTTPS && domain.sslEnabled
        let httpPort     = WebServerPorts.apacheHTTP()
        let httpsPort    = WebServerPorts.apacheHTTPS()
        let httpsSuffix  = WebServerPorts.portSuffix(httpsPort, https: true)
        var listing      = domain; listing.listsDirectories = true      // vekilde listelenecek klasör yok
        let options      = apacheOptions(listing)

        // WebSocket RewriteRule (opsiyonel)
        let wsBlock = domain.websocketEnabled ? """

                # WebSocket Upgrade
                RewriteEngine On
                RewriteCond %{HTTP:Upgrade} websocket [NC]
                RewriteCond %{HTTP:Connection} upgrade [NC]
                RewriteRule ^/?(.*) ws://127.0.0.1:\(port)/$1 [P,L]
        """ : ""

        // SSE — Apache'de gzip'i kapat, X-Accel-Buffering header ekle
        let sseBlock = domain.sseEnabled ? """

                # SSE / Streaming
                SetEnv no-gzip 1
                Header set X-Accel-Buffering "no"
                Header set Cache-Control "no-cache"
        """ : ""

        // `LimitRequestBody` vekilde ve PHP'de YOK SAYILIR, sınır başlıktan okunur.
        let bodyBlock = domain.maxBodySize.flatMap(Domain.bytes).flatMap { $0 > 0 ? $0 : nil }.map { """

                # En büyük istek
                <If "%{HTTP:Content-Length} -gt \($0)">
                    Redirect 413 /
                </If>
        """ } ?? ""

        // Uygulama (backend) kapalıyken Apache'nin çıplak 503'ü yerine kullanıcı dostu mesaj
        let errorDocBlock = "\n            ErrorDocument 503 \"\(appDownHTML(domain: domain.name))\""

        let httpBlock: String
        if redirect {
            httpBlock = """
            # HTTP → HTTPS Yönlendirme
            <VirtualHost *:\(httpPort)>
                ServerName \(domain.name)
                Redirect permanent / https://\(domain.name)\(httpsSuffix)/
            </VirtualHost>
            """
        } else {
            httpBlock = """
            # HTTP (\(httpPort)) — Yönlendirme yok, içerik servis edilir
            <VirtualHost *:\(httpPort)>
                ServerName \(domain.name)

                # Reverse Proxy (WebSocket RewriteRule ProxyPass'ten ÖNCE)
                ProxyPreserveHost On\(wsBlock)
                ProxyPass / http://127.0.0.1:\(port)/
                ProxyPassReverse / http://127.0.0.1:\(port)/\(sseBlock)\(bodyBlock)\(errorDocBlock)\(options)

                ErrorLog "\(PathConfig.httpdLogs)/\(domain.name)-error.log"
                CustomLog "\(PathConfig.httpdLogs)/\(domain.name)-access.log" combined
            </VirtualHost>
            """
        }

        // HTTPS bloğu yalnızca SSL açıksa — var olmayan sertifika Apache'yi çökertir
        let httpsBlock = domain.sslEnabled ? """


        # HTTPS
        <VirtualHost *:\(httpsPort)>
            ServerName \(domain.name)

            # SSL
            SSLEngine on
            SSLCertificateFile "\(certPath)"
            SSLCertificateKeyFile "\(keyPath)"\(apacheHTTP2(domain))

            # Reverse Proxy (WebSocket RewriteRule ProxyPass'ten ÖNCE — upgrade istekleri önce yakalanır)
            ProxyPreserveHost On\(wsBlock)
            ProxyPass / http://127.0.0.1:\(port)/
            ProxyPassReverse / http://127.0.0.1:\(port)/\(sseBlock)\(bodyBlock)\(errorDocBlock)\(options)

            # X-Forwarded-Host'u Apache kendisi ekler; burada da yazılırsa uygulamaya iki değer gider
            RequestHeader set X-Forwarded-Proto "https"

            # Logging
            ErrorLog "\(PathConfig.httpdLogs)/\(domain.name)-error.log"
            CustomLog "\(PathConfig.httpdLogs)/\(domain.name)-access.log" combined
        </VirtualHost>
        """ : ""

        return """
        # ═══════════════════════════════════════════════════════════════════
        # Domain: \(domain.name)
        # Platform: \(platformName) · Apache
        # Port: \(port)
        # SSL: \(domain.sslEnabled ? "Açık" : "Kapalı")
        # Created: \(dateString())
        # ═══════════════════════════════════════════════════════════════════

        \(httpBlock)\(httpsBlock)
        """
    }

    /// Backend (Node/Python/.NET) kapalıyken gösterilen 503 sayfası.
    /// KISIT: tek tırnak (nginx `return 503 '...'`) VE çift tırnak (Apache `ErrorDocument "..."`)
    /// VE `$` (nginx değişkeni) İÇERMEMELİ. Türkçe karakterler (ş, ı, ğ, ü, ö, ç) güvenlidir —
    /// bunlar tırnak/$ değildir; config UTF-8 yazılır, `<meta charset=utf-8>` ile doğru görüntülenir.
    static func appDownHTML(domain: String) -> String {
        "<!doctype html><html lang=tr><head><meta charset=utf-8><title>Uygulama Kapalı</title></head>" +
        "<body style=font-family:-apple-system,sans-serif;text-align:center;padding-top:12vh;color:#333>" +
        "<h1 style=font-size:2.2em>&#9888;&#65039; Uygulama Şu Anda Kapalı</h1>" +
        "<p style=color:#666><b>\(domain)</b> uygulaması henüz başlatılmadı veya durduruldu.</p>" +
        "<p style=color:#999>BRAMPP &rarr; Alan Adları sekmesinden başlatabilirsiniz.</p>" +
        "</body></html>"
    }

    // MARK: - Apache: Static VHost

    private static func apacheStatic(domain: Domain) -> String {
        let certPath = sslCertPath(for: domain.name)
        let keyPath  = sslKeyPath(for: domain.name)
        let redirect = domain.redirectHTTPToHTTPS && domain.sslEnabled
        // SPA açıksa: dosyaya eşleşmeyen tüm yollar index.html'e düşer (mod_dir FallbackResource)
        let spaLine = domain.spaFallback ? "\n            FallbackResource /index.html" : ""
        let options = apacheOptions(domain)
        let httpPort    = WebServerPorts.apacheHTTP()
        let httpsPort   = WebServerPorts.apacheHTTPS()
        let httpsSuffix = WebServerPorts.portSuffix(httpsPort, https: true)

        let httpBlock: String
        if redirect {
            httpBlock = """
            # HTTP → HTTPS Yönlendirme
            <VirtualHost *:\(httpPort)>
                ServerName \(domain.name)
                Redirect permanent / https://\(domain.name)\(httpsSuffix)/
            </VirtualHost>
            """
        } else {
            httpBlock = """
            # HTTP (\(httpPort)) — Yönlendirme yok, içerik servis edilir
            <VirtualHost *:\(httpPort)>
                ServerName \(domain.name)
                DocumentRoot "\(domain.documentRoot)"

                <Directory "\(domain.documentRoot)">
                    Options Indexes FollowSymLinks
                    AllowOverride All
                    Require all granted
                    DirectoryIndex index.html index.htm\(spaLine)
                </Directory>\(options)

                ErrorLog "\(PathConfig.httpdLogs)/\(domain.name)-error.log"
                CustomLog "\(PathConfig.httpdLogs)/\(domain.name)-access.log" combined
            </VirtualHost>
            """
        }

        let httpsBlock = domain.sslEnabled ? """


        # HTTPS
        <VirtualHost *:\(httpsPort)>
            ServerName \(domain.name)
            DocumentRoot "\(domain.documentRoot)"

            # SSL
            SSLEngine on
            SSLCertificateFile "\(certPath)"
            SSLCertificateKeyFile "\(keyPath)"\(apacheHTTP2(domain))

            # Directory
            <Directory "\(domain.documentRoot)">
                Options Indexes FollowSymLinks
                AllowOverride All
                Require all granted
                DirectoryIndex index.html index.htm\(spaLine)
            </Directory>\(options)

            # Logging
            ErrorLog "\(PathConfig.httpdLogs)/\(domain.name)-error.log"
            CustomLog "\(PathConfig.httpdLogs)/\(domain.name)-access.log" combined
        </VirtualHost>
        """ : ""

        return """
        # ═══════════════════════════════════════════════════════════════════
        # Domain: \(domain.name)
        # Platform: Static · Apache
        # SSL: \(domain.sslEnabled ? "Açık" : "Kapalı")
        # Created: \(dateString())
        # ═══════════════════════════════════════════════════════════════════

        \(httpBlock)\(httpsBlock)
        """
    }

    // MARK: - Nginx: PHP Server Block

    private static func nginxPHP(domain: Domain) -> String {
        let phpPort  = (domain.phpVersion ?? .standard).port
        let backend  = PHPSitePools.socket(for: domain).map { "unix:\($0)" } ?? "127.0.0.1:\(phpPort)"
        // Nginx'in görünmeyen 1 MB sınırı ve 60 saniyesi yerine PHP'nin kendi ayarları geçerli olsun
        let options  = nginxHidden + """

            client_max_body_size 0;
            fastcgi_read_timeout 3600s;
        """ + nginxOptions(domain, upstream: "fastcgi")
        let certPath = sslCertPath(for: domain.name)
        let keyPath  = sslKeyPath(for: domain.name)
        let redirect = domain.redirectHTTPToHTTPS && domain.sslEnabled
        // Nginx'in GÜNCEL portları — kullanıcı portu değiştirdiyse server blokları da uymalı
        let httpPort  = WebServerPorts.nginxHTTP()
        let httpsPort = WebServerPorts.nginxHTTPS()

        let httpBlock: String
        if redirect {
            httpBlock = """
            # HTTP → HTTPS Yönlendirme
            server {
                listen      \(httpPort);
                server_name \(domain.name);
                return 301  https://\(domain.name):\(httpsPort)$request_uri;
            }
            """
        } else {
            httpBlock = """
            # HTTP (\(httpPort)) — Yönlendirme yok, içerik servis edilir
            server {
                listen      \(httpPort);
                server_name \(domain.name);
                root        "\(domain.documentRoot)";

                index index.php index.html;
            \(options)

                location / {
                    try_files $uri $uri/ /index.php?$query_string;
                }

                location ~ \\.php$ {
                    fastcgi_pass   \(backend);
                    fastcgi_index  index.php;
                    fastcgi_param  SCRIPT_FILENAME $document_root$fastcgi_script_name;
                    include        fastcgi_params;
                }

                access_log "\(PathConfig.nginxLogs)/\(domain.name)-access.log";
                error_log  "\(PathConfig.nginxLogs)/\(domain.name)-error.log";
            }
            """
        }

        // HTTPS bloğu yalnızca SSL açıksa — var olmayan sertifika `nginx -t`'yi çökertir
        let httpsBlock = domain.sslEnabled ? """


        # HTTPS
        server {
            listen      \(httpsPort) ssl;\(nginxHTTP2(domain))
            server_name \(domain.name);
            root        "\(domain.documentRoot)";

            ssl_certificate     "\(certPath)";
            ssl_certificate_key "\(keyPath)";

            index index.php index.html;
        \(options)

            location / {
                try_files $uri $uri/ /index.php?$query_string;
            }

            # PHP-FPM
            location ~ \\.php$ {
                fastcgi_pass   \(backend);
                fastcgi_index  index.php;
                fastcgi_param  SCRIPT_FILENAME $document_root$fastcgi_script_name;
                include        fastcgi_params;
            }

            access_log "\(PathConfig.nginxLogs)/\(domain.name)-access.log";
            error_log  "\(PathConfig.nginxLogs)/\(domain.name)-error.log";
        }
        """ : ""

        return """
        # ═══════════════════════════════════════════════════════════════════
        # Domain: \(domain.name)
        # Platform: PHP \((domain.phpVersion ?? .standard).rawValue) · Nginx
        # SSL: \(domain.sslEnabled ? "Açık" : "Kapalı")
        # Created: \(dateString())
        # ═══════════════════════════════════════════════════════════════════

        \(httpBlock)\(httpsBlock)
        """
    }

    // MARK: - Nginx: Reverse Proxy (Node.js, Python, .NET)

    private static func nginxProxy(domain: Domain, port: Int) -> String {
        let certPath     = sslCertPath(for: domain.name)
        let keyPath      = sslKeyPath(for: domain.name)
        let platformName = domain.platform.displayName
        let redirect     = domain.redirectHTTPToHTTPS && domain.sslEnabled
        let httpPort     = WebServerPorts.nginxHTTP()
        let httpsPort    = WebServerPorts.nginxHTTPS()

        // Boş alan sınırsız demektir; yazılmazsa Nginx 1 MB'ta keser.
        let bodyLine = "\n                client_max_body_size \(domain.maxBodySize.flatMap(Domain.bytes) ?? 0);"
        let options  = """

            # .env ve .git açılmaz
            location ~* /\\.(env(\\.[^/]*)?|git|svn|hg)(/|$) { return 404; }
        """ + (domain.sseEnabled && !domain.grpcEnabled ? "\n    add_header X-Accel-Buffering no;" : "")
            + nginxOptions(domain, upstream: domain.grpcEnabled ? "grpc" : "proxy")

        // location / içeriği: gRPC veya HTTP proxy
        let locationContent: String
        if domain.grpcEnabled {
            // gRPC — HTTP/2 üzerinden; local app TLS kullanmıyorsa grpc://, kullanıyorsa grpcs://
            locationContent = """
                    grpc_pass           grpc://127.0.0.1:\(port);
                    grpc_set_header     Host $host;
                    grpc_set_header     X-Real-IP $remote_addr;
                    grpc_set_header     X-Forwarded-For $proxy_add_x_forwarded_for;
                    grpc_set_header     X-Forwarded-Proto $scheme;\(bodyLine)
            """
        } else {
            // WebSocket upgrade headers
            let wsHeaders: String
            if domain.websocketEnabled {
                wsHeaders = """
                        proxy_set_header        Upgrade $http_upgrade;
                        proxy_set_header        Connection "upgrade";
                        proxy_cache_bypass      $http_upgrade;
                """
            } else {
                wsHeaders = """
                        proxy_set_header        Connection "";
                """
            }
            // SSE / Streaming — proxy buffering kapatılır
            let sseLines = domain.sseEnabled ? """

                        proxy_buffering         off;
                        proxy_cache             off;
            """ : ""

            locationContent = """
                    proxy_pass              http://127.0.0.1:\(port);
                    proxy_http_version      1.1;
            \(wsHeaders)
                    proxy_set_header        Host $host;
                    proxy_set_header        X-Real-IP $remote_addr;
                    proxy_set_header        X-Forwarded-For $proxy_add_x_forwarded_for;
                    proxy_set_header        X-Forwarded-Proto $scheme;
                    proxy_set_header        X-Forwarded-Host \(domain.name);
                    proxy_read_timeout      86400;\(sseLines)\(bodyLine)
            """
        }

        // Backend kapalıyken (502/504) nginx'in çıplak hata sayfası yerine kullanıcı dostu mesaj.
        // gRPC modunda eklenmez — gRPC istemcileri HTML beklemez.
        let appDownBlock = domain.grpcEnabled ? "" : """


                # Uygulama kapalıyken kullanıcı dostu mesaj
                error_page 502 503 504 = @app_down;
                location @app_down {
                    default_type text/html;
                    return 503 '\(appDownHTML(domain: domain.name))';
                }
        """

        let locationBlock = """
                location / {
            \(locationContent)
                }\(appDownBlock)
        """

        let httpBlock: String
        if redirect {
            httpBlock = """
            # HTTP → HTTPS Yönlendirme
            server {
                listen      \(httpPort);
                server_name \(domain.name);
                return 301  https://\(domain.name):\(httpsPort)$request_uri;
            }
            """
        } else {
            // gRPC HTTP/2 gerektirir — düz-metin (h2c) dinleyicide de http2 açık olmalı,
            // aksi halde SSL kapalıyken gRPC istekleri sessizce başarısız olur.
            let plainHttp2 = domain.grpcEnabled ? "\n                http2       on;" : ""
            httpBlock = """
            # HTTP (\(httpPort)) — Yönlendirme yok, içerik servis edilir
            server {
                listen      \(httpPort);\(plainHttp2)
                server_name \(domain.name);
            \(options)

            \(locationBlock)

                access_log "\(PathConfig.nginxLogs)/\(domain.name)-access.log";
                error_log  "\(PathConfig.nginxLogs)/\(domain.name)-error.log";
            }
            """
        }

        let httpsBlock = domain.sslEnabled ? """


        # HTTPS
        server {
            listen      \(httpsPort) ssl;\(nginxHTTP2(domain))
            server_name \(domain.name);

            ssl_certificate     "\(certPath)";
            ssl_certificate_key "\(keyPath)";
        \(options)

        \(locationBlock)

            access_log "\(PathConfig.nginxLogs)/\(domain.name)-access.log";
            error_log  "\(PathConfig.nginxLogs)/\(domain.name)-error.log";
        }
        """ : ""

        return """
        # ═══════════════════════════════════════════════════════════════════
        # Domain: \(domain.name)
        # Platform: \(platformName) · Nginx
        # Uygulama Portu: \(port)
        # SSL: \(domain.sslEnabled ? "Açık" : "Kapalı")
        # Created: \(dateString())
        # ═══════════════════════════════════════════════════════════════════

        \(httpBlock)\(httpsBlock)
        """
    }

    // MARK: - Nginx: Static Server Block

    private static func nginxStatic(domain: Domain) -> String {
        let certPath = sslCertPath(for: domain.name)
        let keyPath  = sslKeyPath(for: domain.name)
        // SPA açıksa bulunamayan yollar index.html'e düşer (istemci-taraflı router)
        let spaTry = domain.spaFallback ? "/index.html" : "=404"
        let options = nginxHidden + nginxOptions(domain, upstream: "proxy")
        let redirect = domain.redirectHTTPToHTTPS && domain.sslEnabled
        let httpPort  = WebServerPorts.nginxHTTP()
        let httpsPort = WebServerPorts.nginxHTTPS()

        let httpBlock: String
        if redirect {
            httpBlock = """
            # HTTP → HTTPS Yönlendirme
            server {
                listen      \(httpPort);
                server_name \(domain.name);
                return 301  https://\(domain.name):\(httpsPort)$request_uri;
            }
            """
        } else {
            httpBlock = """
            # HTTP (\(httpPort)) — Yönlendirme yok, içerik servis edilir
            server {
                listen      \(httpPort);
                server_name \(domain.name);
                root        "\(domain.documentRoot)";

                index index.html index.htm;
            \(options)

                location / {
                    try_files $uri $uri/ \(spaTry);
                }

                access_log "\(PathConfig.nginxLogs)/\(domain.name)-access.log";
                error_log  "\(PathConfig.nginxLogs)/\(domain.name)-error.log";
            }
            """
        }

        let httpsBlock = domain.sslEnabled ? """


        # HTTPS
        server {
            listen      \(httpsPort) ssl;\(nginxHTTP2(domain))
            server_name \(domain.name);
            root        "\(domain.documentRoot)";

            ssl_certificate     "\(certPath)";
            ssl_certificate_key "\(keyPath)";

            index index.html index.htm;
        \(options)

            location / {
                try_files $uri $uri/ \(spaTry);
            }

            access_log "\(PathConfig.nginxLogs)/\(domain.name)-access.log";
            error_log  "\(PathConfig.nginxLogs)/\(domain.name)-error.log";
        }
        """ : ""

        return """
        # ═══════════════════════════════════════════════════════════════════
        # Domain: \(domain.name)
        # Platform: Static · Nginx
        # SSL: \(domain.sslEnabled ? "Açık" : "Kapalı")
        # Created: \(dateString())
        # ═══════════════════════════════════════════════════════════════════

        \(httpBlock)\(httpsBlock)
        """
    }

    // MARK: - Apache: Varsayılan localhost VHost

    /// Varsayılan localhost vhost'u (000-localhost.conf).
    ///
    /// Apache, Host başlığı hiçbir ServerName ile eşleşmeyen istekleri o porttaki
    /// İLK VirtualHost'a düşürür. Bu dosya olmadan `localhost` istekleri alfabetik
    /// ilk domain vhost'una gider — ör. localhost/phpmyadmin'in bir domaine
    /// yönlenmesi bu yüzden olur. 000- öneki dosyanın ilk yüklenmesini garantiler.
    static func apacheLocalhostDefault(phpPort: Int) -> String {
        let root = PathConfig.localhostDir
        let cert = "\(PathConfig.localhostSSLDir)/cert.pem"
        let key  = "\(PathConfig.localhostSSLDir)/key.pem"
        let sslAvailable = FileHelper.exists(cert) && FileHelper.exists(key)
        let httpPort  = WebServerPorts.apacheHTTP()
        let httpsPort = WebServerPorts.apacheHTTPS()

        let directoryBlock = """
            <Directory "\(root)">
                Options Indexes FollowSymLinks
                AllowOverride All
                Require all granted
                DirectoryIndex index.php index.html
            </Directory>
        """

        let httpsBlock = sslAvailable ? """


        # HTTPS (\(httpsPort)) — varsayılan sunucu
        <VirtualHost *:\(httpsPort)>
            ServerName localhost
            ServerAlias 127.0.0.1
            DocumentRoot "\(root)"

            SSLEngine on
            SSLCertificateFile "\(cert)"
            SSLCertificateKeyFile "\(key)"

            <FilesMatch \\.php$>
                SetHandler "proxy:fcgi://127.0.0.1:\(phpPort)"
            </FilesMatch>

        \(directoryBlock)
        </VirtualHost>
        """ : ""

        return """
        # ═══════════════════════════════════════════════════════════════════
        # Varsayılan localhost VirtualHost — BRAMPP tarafından yönetilir
        # Bu dosya alfabetik olarak İLK yüklenir (000- öneki).
        # Host başlığı eşleşmeyen istekler (localhost, 127.0.0.1 dahil) buraya
        # düşer — domain vhost'larına yönlenme/redirect sorununu önler.
        # ═══════════════════════════════════════════════════════════════════

        <VirtualHost *:\(httpPort)>
            ServerName localhost
            ServerAlias 127.0.0.1
            DocumentRoot "\(root)"

            <FilesMatch \\.php$>
                SetHandler "proxy:fcgi://127.0.0.1:\(phpPort)"
            </FilesMatch>

        \(directoryBlock)
        </VirtualHost>\(httpsBlock)
        """
    }

    // MARK: - Apache Include Snippets

    static func virtualHostsIncludeConfig() -> String {
        "IncludeOptional \(PathConfig.vhostsDir)/*.conf"
    }

    static func phpmyadminIncludeConfig() -> String {
        "IncludeOptional \(PathConfig.phpmyadminConf)"
    }


    // MARK: - phpMyAdmin Global Config

    /// Adminer için httpd.conf'a eklenecek IncludeOptional satırı
    static func adminerIncludeConfig() -> String {
        "IncludeOptional \(PathConfig.adminerConf)"
    }

    /// phpMyAdmin ve Adminer'e kim girebilir: yalnızca bu Mac'in tarayıcısı. phpMyAdmin'e PAROLASIZ
    /// root ile girilir, dışarıya açılması bütün veritabanlarını açmak demektir.
    ///
    /// `Require local` tek başına yetmez: paylaşılan bir sitenin ziyaretçisi de cloudflared üzerinden
    /// 127.0.0.1'den bağlanır. Onu tünelin eklediği başlıklar ele verir. Son satır, adı hiçbir siteyle
    /// eşleşmeyip varsayılan siteye düşen isteği reddeder: 127.0.0.1'e yönlendirilmiş yabancı bir ad.
    ///
    /// Kural KLASÖRE bağlıdır. Adrese bağlı olan (`<LocationMatch "\.php$">`) `/phpmyadmin/index.php/`
    /// yazılarak aşılıyordu; ayrıca `<Location>` içindeki bir `Require` buradakinin yerine geçer.
    static let localBrowserOnly = """
        <RequireAll>
            Require local
            Require expr "-z %{HTTP:Cf-Ray} && -z %{HTTP:X-Forwarded-For}"
            Require expr "%{HTTP_HOST} =~ m#^(localhost|127\\.0\\.0\\.1|\\[::1\\])(:[0-9]+)?$#i || %{DOCUMENT_ROOT} != '\(PathConfig.localhostDir)'"
        </RequireAll>
    """

    /// Adminer Apache yapılandırması (extra/adminer.conf).
    /// phpMyAdmin ile aynı desen: Alias + Directory + PHP-FPM handler.
    /// Tek dosya (index.php) hem MySQL/MariaDB hem PostgreSQL'i yönetir.
    static func adminerApacheConfig(phpPort: Int = PHPVersion.standard.port) -> String {
        """
        # ═══════════════════════════════════════════════════════════════════
        # Adminer — tek dosyalı web veritabanı yöneticisi
        # Erişim: https://localhost/adminer  (MySQL/MariaDB + PostgreSQL)
        # Yalnızca bu Mac'in tarayıcısından açılır.
        # ═══════════════════════════════════════════════════════════════════

        # SIRA ÖNEMLİ: Apache Alias'ları YAZILDIKLARI sırada dener ve ilk eşleşeni kullanır.
        # Eğik çizgisiz olan (`/adminer`) eğik çizgilinin ÖNEKİ olduğundan, önce yazılırsa
        # ikincisi hiçbir zaman eşleşmez ve `apachectl configtest` şu uyarıyı üretir:
        # "AH00671: The Alias directive … will probably never match because it overlaps an
        # earlier Alias." Özel olan (eğik çizgili) önce gelir.
        Alias /adminer/ \(PathConfig.adminerDir)/
        Alias /adminer \(PathConfig.adminerDir)

        <Directory \(PathConfig.adminerDir)/>
            Options FollowSymLinks
            AllowOverride None
            DirectoryIndex index.php
        \(localBrowserOnly)
        </Directory>

        <LocationMatch "^/adminer/.*\\.php$">
            SetHandler "proxy:fcgi://127.0.0.1:\(phpPort)"
        </LocationMatch>
        """
    }

    static func phpmyadminConfig(phpPort: Int = PHPVersion.standard.port) -> String {
        """
        # ═══════════════════════════════════════════════════════════════════
        # phpMyAdmin Global Alias
        # Erişim: https://localhost/phpmyadmin
        # Yalnızca bu Mac'in tarayıcısından açılır.
        # ═══════════════════════════════════════════════════════════════════

        # SIRA ÖNEMLİ — gerekçe için adminerApacheConfig'teki nota bakın: eğik çizgisiz
        # Alias, eğik çizgilinin öneki olduğu için özel olan ÖNCE yazılır, yoksa Apache
        # AH00671 uyarısı verir.
        Alias /phpmyadmin/ \(PathConfig.phpmyadminDir)/
        Alias /phpmyadmin \(PathConfig.phpmyadminDir)

        <Directory \(PathConfig.phpmyadminDir)/>
            Options Indexes FollowSymLinks MultiViews
            AllowOverride All
            DirectoryIndex index.php index.html
        \(localBrowserOnly)
        </Directory>

        <Location "/phpmyadmin/setup">
            Require all denied
        </Location>

        <LocationMatch "^/phpmyadmin/.*\\.php$">
            SetHandler "proxy:fcgi://127.0.0.1:\(phpPort)"
        </LocationMatch>
        """
    }

    /// phpMyAdmin config.inc.php içeriği.
    /// `blowfish_secret` kurulum sırasında bir kez üretilir ve sabit olarak yazılır (geçici anahtar uyarısı çıkmaz).
    static func phpmyadminLocalConfig() -> String {
        let secret = generateBlowfishSecret()
        return """
        <?php
        declare(strict_types=1);

        $i = 1;

        /* Cookie şifrelemesi için 32-byte rastgele anahtar (BRAMPP tarafından üretildi) */
        $cfg['blowfish_secret'] = '\(secret)';

        /* Authentication type */
        $cfg['Servers'][$i]['auth_type'] = 'cookie';

        /* Server parameters */
        $cfg['Servers'][$i]['host'] = '127.0.0.1';
        $cfg['Servers'][$i]['compress'] = true;
        $cfg['Servers'][$i]['AllowNoPassword'] = true;

        $cfg['Servers'][$i]['hide_db'] = '^(information_schema|mysql|performance_schema|sys)$';
        """
    }

    /// Tam olarak 32 görünür ASCII karakterinden oluşan rastgele bir blowfish_secret üretir.
    /// phpMyAdmin, tam 32-byte anahtar olmadığında geçici anahtar üretip uyarı gösterir.
    static func generateBlowfishSecret() -> String {
        let pool = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#%^&*-_=+?")
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, 32, &bytes)
        return String(bytes.map { pool[Int($0) % pool.count] })
    }

    // MARK: - Sample Files

    static func samplePHP(domain: String, phpVersion: String) -> String {
        """
        <?php
        /**
         * \(domain)
         * PHP Version: \(phpVersion)
         * Created by BRAMPP
         */

        echo "<h1>🐘 \(domain)</h1>";
        echo "<p>PHP " . phpversion() . " çalışıyor!</p>";
        echo "<hr>";
        phpinfo();
        """
    }

    static func sampleNodeJS(domain: String, port: Int) -> String {
        """
        /**
         * \(domain)
         * Node.js Application
         * Created by BRAMPP
         *
         * Port, start.sh'ın export ettiği PORT ortam değişkeninden okunur —
         * domain ayarlarından port değiştirilirse uygulama otomatik uyum sağlar
         * (sabit port gömülü olsaydı değişiklik sonrası 502 alınırdı).
         */

        const http = require('http');
        const PORT = Number(process.env.PORT) || \(port);

        const server = http.createServer((req, res) => {
            res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
            res.end(`
                <h1>🟩 \(domain)</h1>
                <p>Node.js ${process.version} çalışıyor!</p>
                <p>Port: ${PORT}</p>
            `);
        });

        server.listen(PORT, '127.0.0.1', () => {
            console.log(`Server running at http://127.0.0.1:${PORT}/`);
        });
        """
    }

    static func samplePackageJSON(domain: String) -> String {
        """
        {
            "name": "\(domain.replacingOccurrences(of: ".", with: "-"))",
            "version": "1.0.0",
            "description": "Generated by BRAMPP",
            "main": "app.js",
            "scripts": {
                "start": "node app.js",
                "dev": "nodemon app.js"
            },
            "keywords": [],
            "author": "",
            "license": "ISC"
        }
        """
    }

    static func samplePython(domain: String, framework: PythonFramework) -> String {
        switch framework {
        case .fastapi:
            return """
            \"\"\"
            \(domain)
            FastAPI Application
            Created by BRAMPP
            \"\"\"

            from fastapi import FastAPI

            app = FastAPI(title="\(domain)")

            @app.get("/")
            def root():
                return {
                    "message": "🐍 \(domain) çalışıyor!",
                    "framework": "FastAPI"
                }

            @app.get("/health")
            def health():
                return {"status": "ok"}
            """

        case .django:
            return """
            # Django projesi için:
            # django-admin startproject \(domain.replacingOccurrences(of: ".", with: "_")) .
            """

        case .flask:
            return """
            \"\"\"
            \(domain)
            Flask Application
            Created by BRAMPP
            \"\"\"

            from flask import Flask

            app = Flask(__name__)

            @app.route('/')
            def index():
                return '<h1>🐍 \(domain)</h1><p>Flask çalışıyor!</p>'

            if __name__ == '__main__':
                app.run(debug=True)
            """
        }
    }

    static func sampleRequirements(framework: PythonFramework) -> String {
        framework.packages.joined(separator: "\n")
    }

    static func sampleHTML(domain: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="tr">
        <head>
            <meta charset="UTF-8">
            <meta name="viewport" content="width=device-width, initial-scale=1.0">
            <title>\(domain)</title>
            <style>
                body {
                    font-family: -apple-system, BlinkMacSystemFont, sans-serif;
                    display: flex;
                    justify-content: center;
                    align-items: center;
                    min-height: 100vh;
                    margin: 0;
                    background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
                    color: white;
                }
                .container { text-align: center; }
                h1 { font-size: 3em; margin-bottom: 0.5em; }
                p  { font-size: 1.2em; opacity: 0.9; }
            </style>
        </head>
        <body>
            <div class="container">
                <h1>📄 \(domain)</h1>
                <p>Static site çalışıyor!</p>
                <p>Created by BRAMPP</p>
            </div>
        </body>
        </html>
        """
    }

    // MARK: - Süreç başlatma: NativeProcessManager.buildStartScript

    // MARK: - Path Helpers

    private static func sslCertPath(for domain: String) -> String {
        "\(PathConfig.sslDir)/\(domain)/cert.pem"
    }

    private static func sslKeyPath(for domain: String) -> String {
        "\(PathConfig.sslDir)/\(domain)/key.pem"
    }

    private static func dateString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }
}
