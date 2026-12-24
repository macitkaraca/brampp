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

    /// Tarayıcı ASCII dışındaki harfleri farklı kodlar, doğru parola reddedilirdi.
    nonisolated static func isValid(_ password: String) -> Bool {
        (4...64).contains(password.count) && password.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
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

    var id: String { domainName }

    var isLive: Bool {
        if case .active = state, publicURL != nil { return true }
        return false
    }
}
