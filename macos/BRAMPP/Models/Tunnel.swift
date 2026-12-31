import Foundation

/// Paylaşım ekranındaki DNS satırları: ziyaretçinin DNS'i adresi görüyor mu?
/// Değer, sorulacak sunucudur; boş olan bu Mac'in kendi çözümleyicisidir.
enum DNSServer: String, CaseIterable {
    case thisMac = "", cloudflare = "1.1.1.1", google = "8.8.8.8", openDNS = "208.67.222.222"
}

/// Parolayla paylaşılan site. Parola yalnızca bellekte durur; diske özeti yazılır ve paylaşım bitince silinir.
struct ShareRule: Equatable {
    let domain: Domain
    let user: String
    let password: String

    var file: String { PathConfig.tunnelPassword(domain: domain.name) }

    /// Apache parola dosyasını site klasörüne bağlar (`VHostTemplates.shareRules`): aynı klasördeki iki siteden yalnızca
    /// birinin bilgileri geçerli olur, öbürünün ziyaretçisi doğru parolayla da giremez.
    func clashes(with other: ShareRule) -> Bool {
        domain.name != other.domain.name
            && [self, other].allSatisfy { $0.domain.webServer == .apache && !TunnelManager.appPlatforms.contains($0.domain.platform) }
            && (user, password) != (other.user, other.password)
            && folder == other.folder
    }

    /// `..` ve `.` çözülür: Apache de çözer.
    private var folder: [String] { URL(fileURLWithPath: domain.sitePath).standardizedFileURL.pathComponents }

    /// Tarayıcı ASCII dışındaki harfleri farklı kodlar, doğru parola reddedilirdi.
    nonisolated static func isValid(_ password: String) -> Bool {
        (4...64).contains(password.count) && isPlain(password)
    }

    /// `:` adı paroladan ayırır, `#` ile başlayan satır parola dosyasında yorumdur.
    nonisolated static func isValidUser(_ user: String) -> Bool {
        (1...64).contains(user.count) && isPlain(user) && !user.contains(where: ":#".contains)
    }

    nonisolated private static func isPlain(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }

    /// Telefonda yazılacağı için birbirine benzeyen harfler (l, 1, o, 0) yok.
    static func randomPassword() -> String {
        String((0..<8).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! })
    }
}

/// Bir alan adı için açılmış Cloudflare Quick Tunnel.
///
/// KALICI DEĞİLDİR: diske yazılmaz, uygulama yeniden açıldığında hiçbir tünel geri
/// gelmez. Herkese açık bir adresin kullanıcının haberi olmadan yeniden canlanması
/// kabul edilebilir bir varsayılan değil.
struct Tunnel: Identifiable, Equatable {
    enum State: Equatable {
        /// cloudflared başlatıldı, adres henüz log dosyasında görünmedi
        case starting
        /// Adres alındı — açılması için ayrıca DNS'e yazılması gerekir (`isPublished`)
        case active
        /// Süreç öldü ya da adres zaman aşımına uğradı
        case failed(String)
    }

    /// Alan adı — aynı zamanda kimlik: bir alan adının tek tüneli olur
    let domainName: String
    /// cloudflared'in yerelde hedeflediği adres (`https://projem.test`)
    let origin: String
    /// `https://<rastgele>.trycloudflare.com` — henüz alınmadıysa nil
    var publicURL: String?
    var pid: Int?
    var startedAt: Date
    var state: State
    /// Cloudflare adresi DNS'e yazdı mı? Yazana kadar adres hiçbir yerde açılmaz.
    var isPublished = false
    /// Adresi gören (`true`) ve sorulduğu hâlde göremeyen (`false`) DNS'ler. Kayıt yoksa yanıt bekleniyor.
    var dns: [DNSServer: Bool] = [:]
    /// Parola isteniyorsa kuralı
    var rule: ShareRule? = nil
    /// Kendiliğinden kapanacağı an. `nil`: durdurulana kadar açık kalır.
    var endsAt: Date?
    /// Cloudflare tüneli sildi, süreç bu yüzden kapatılıyor (`TunnelManager.watchLoss`).
    var isLost = false

    /// Pencerede sunulan süreler (dakika). `0`: süresiz.
    static let limits = [0, 60, 240, 480, 1440]

    var id: String { domainName }

    var isLive: Bool {
        if case .active = state, publicURL != nil { return true }
        return false
    }
}
