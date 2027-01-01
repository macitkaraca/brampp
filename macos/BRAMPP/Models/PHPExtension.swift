import SwiftUI

/// PHP Extension kategorileri
enum ExtensionCategory: String, CaseIterable, Identifiable {
    case image = "image"
    case database = "database"
    case debug = "debug"
    case cache = "cache"
    case crypto = "crypto"
    case format = "format"
    case network = "network"
    case utility = "utility"
    
    var id: String { rawValue }
    
    var displayName: String {
        switch self {
        case .image: return "Görsel İşleme"
        case .database: return "Veritabanı"
        case .debug: return "Debug & Profiling"
        case .cache: return "Cache"
        case .crypto: return "Güvenlik & Crypto"
        case .format: return "Dosya Formatları"
        case .network: return "Network & API"
        case .utility: return "Utility"
        }
    }
    
    var icon: String {
        switch self {
        case .image: return "🖼️"
        case .database: return "🗄️"
        case .debug: return "🐛"
        case .cache: return "📦"
        case .crypto: return "🔐"
        case .format: return "📄"
        case .network: return "🌐"
        case .utility: return "🔧"
        }
    }
}

/// PHP Extension modeli
struct PHPExtension: Identifiable {
    let id: String
    let name: String
    let description: String
    let category: ExtensionCategory
    let isBuiltIn: Bool
    let dependency: String?
    var isInstalled: Bool
    var isEnabled: Bool
    var version: String?
    var configFile: String?
    
    init(
        name: String,
        description: String,
        category: ExtensionCategory,
        isBuiltIn: Bool = false,
        dependency: String? = nil,
        isInstalled: Bool = false,
        isEnabled: Bool = false,
        version: String? = nil
    ) {
        self.id = name
        self.name = name
        self.description = description
        self.category = category
        self.isBuiltIn = isBuiltIn
        self.dependency = dependency
        self.isInstalled = isInstalled
        self.isEnabled = isEnabled
        self.version = version
        self.configFile = isBuiltIn ? nil : "ext-\(name).ini"
    }
    
    /// Bu PHP'ye kuran betik. Eksik Homebrew paketlerini de indirir, `pecl`in sorularını varsayılanlarla geçer.
    func installScript(php: String, brewPrefix: String) -> String {
        let tools = ["autoconf", "pkgconf"] + (dependency.map { [$0] } ?? [])
        // pecl bu ikisinin yerini kendisi bulamaz. Homebrew'un libmemcached'i SASL'sızdır, macOS'un zlib'i SDK'nın içindedir.
        let options = switch name {
        case "memcached": #"with-libmemcached-dir=\"$brew/opt/libmemcached\" with-zlib-dir=\"$(xcrun --show-sdk-path)/usr\" enable-memcached-sasl=\"no\""#
        case "yaml": #"with-yaml=\"$brew/opt/libyaml\""#
        default: ""
        }
        return """
        brew=\(Shell.quote(brewPrefix)); export HOMEBREW_NO_ASK=1
        for tool in \(tools.joined(separator: " ")); do
          [ -d "$brew/opt/$tool" ] || "$brew/bin/brew" install "$tool" || exit 1
        done
        pecl="$brew/opt/php@\(php)/bin/pecl"
        "$pecl" uninstall -r \(name) >/dev/null 2>&1      # yalnız kaydı siler: silinip yeniden kurulan PHP'de eski kayıt kalıyor
        "$pecl" install\(options.isEmpty ? "" : " -D \"\(options)\"") \(name) </dev/null
        """
    }
}

// MARK: - Default Extensions

extension PHPExtension {
    
    /// Popüler extension listesi
    static let popularExtensions: [PHPExtension] = [
        // Görsel İşleme
        PHPExtension(
            name: "imagick",
            description: "ImageMagick binding for PHP",
            category: .image,
            dependency: "imagemagick"
        ),
        PHPExtension(
            name: "gd",
            description: "GD Graphics Library",
            category: .image,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "exif",
            description: "EXIF metadata okuma",
            category: .image,
            isBuiltIn: true
        ),
        
        // Veritabanı
        PHPExtension(
            name: "pdo_mysql",
            description: "MySQL PDO driver",
            category: .database,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "mysqli",
            description: "MySQL Improved",
            category: .database,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "pdo_pgsql",
            description: "PostgreSQL PDO driver",
            category: .database,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "pgsql",
            description: "PostgreSQL native driver",
            category: .database,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "redis",
            description: "PHP extension for Redis",
            category: .database
        ),
        PHPExtension(
            name: "mongodb",
            description: "MongoDB driver",
            category: .database
        ),
        
        // Debug
        PHPExtension(
            name: "xdebug",
            description: "Debugger and Profiler",
            category: .debug
        ),
        PHPExtension(
            name: "pcov",
            description: "Code coverage driver",
            category: .debug
        ),
        
        // Cache
        PHPExtension(
            name: "opcache",
            description: "Zend OPcache",
            category: .cache,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "apcu",
            description: "APC User Cache",
            category: .cache
        ),
        PHPExtension(
            name: "memcached",
            description: "Memcached client",
            category: .cache,
            dependency: "libmemcached"
        ),
        
        // Crypto
        PHPExtension(
            name: "openssl",
            description: "OpenSSL functions",
            category: .crypto,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "sodium",
            description: "Modern cryptography",
            category: .crypto,
            isBuiltIn: true
        ),
        
        // Format
        PHPExtension(
            name: "zip",
            description: "ZIP archive support",
            category: .format,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "xml",
            description: "XML processing",
            category: .format,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "json",
            description: "JSON support",
            category: .format,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "yaml",
            description: "YAML parser",
            category: .format,
            dependency: "libyaml"
        ),
        
        // Network
        PHPExtension(
            name: "curl",
            description: "cURL library",
            category: .network,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "soap",
            description: "SOAP client/server",
            category: .network,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "sockets",
            description: "Low-level sockets",
            category: .network,
            isBuiltIn: true
        ),
        
        // Utility
        PHPExtension(
            name: "intl",
            description: "Internationalization",
            category: .utility,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "mbstring",
            description: "Multibyte String",
            category: .utility,
            isBuiltIn: true
        ),
        PHPExtension(
            name: "bcmath",
            description: "Arbitrary precision math",
            category: .utility,
            isBuiltIn: true
        ),
    ]
}

// MARK: - PHP INI Settings

/// php.ini'nin pencerede gösterilen bir ayarı. Dosyada yoksa `currentValue`, PHP'nin gerçekten kullandığı değerdir.
struct PHPIniSetting: Identifiable {
    let name: String
    /// Açıklamanın katalog anahtarı
    let description: String
    let options: [String]
    let recommended: String
    var currentValue: String

    var id: String { name }

    init(_ name: String, _ description: String, _ options: [String], builtIn: String, recommended: String) {
        self.name = name
        self.description = description
        self.options = options
        self.recommended = recommended
        currentValue = builtIn
    }

    /// Önerilenler ölçülerek seçildi (M4 Pro, PHP 8.5, aynı PHP'yi paylaşan 8 büyük site): OPcache'in 128 MB'lık yeri dolunca sayfa
    /// 74 ms, 512 MB'ta 1,2 ms. Yer yalnızca kullanıldıkça ayrılır. JIT ve `realpath_cache` bir şey kazandırmadı, yazılmaz; JIT ayrıca
    /// Xdebug ile çalışmaz. `post_max_size` dosya sınırından büyük olmalı: eşitse tam sınırdaki dosya reddedilir.
    static let commonSettings: [PHPIniSetting] = [
        PHPIniSetting("opcache.memory_consumption", "ini.opcacheMemory", ["128", "256", "512", "1024"], builtIn: "128", recommended: "512"),
        PHPIniSetting("opcache.max_accelerated_files", "ini.opcacheFiles", ["10000", "30000", "60000"], builtIn: "10000", recommended: "30000"),
        PHPIniSetting("opcache.interned_strings_buffer", "ini.opcacheStrings", ["8", "16", "32", "64"], builtIn: "8", recommended: "32"),
        PHPIniSetting("memory_limit", "ini.memory", ["128M", "256M", "512M", "1G", "2G"], builtIn: "128M", recommended: "512M"),
        PHPIniSetting("max_execution_time", "ini.time", ["30", "60", "120", "300", "0"], builtIn: "30", recommended: "120"),
        PHPIniSetting("upload_max_filesize", "ini.upload", ["2M", "32M", "64M", "128M", "512M"], builtIn: "2M", recommended: "128M"),
        PHPIniSetting("post_max_size", "ini.post", ["8M", "32M", "64M", "160M", "544M"], builtIn: "8M", recommended: "160M"),
        PHPIniSetting("max_input_vars", "ini.inputVars", ["1000", "3000", "5000", "10000"], builtIn: "1000", recommended: "5000"),
        PHPIniSetting("display_errors", "ini.displayErrors", ["On", "Off"], builtIn: "On", recommended: "On"),
        PHPIniSetting("error_reporting", "ini.errorReporting", ["E_ALL", "E_ALL & ~E_NOTICE", "E_ALL & ~E_NOTICE & ~E_DEPRECATED"],
                      builtIn: "E_ALL", recommended: "E_ALL"),
        PHPIniSetting("date.timezone", "ini.timezone", ["UTC", "Europe/Istanbul", "Europe/London", "America/New_York"],
                      builtIn: "UTC", recommended: TimeZone.current.identifier),
    ]
}
