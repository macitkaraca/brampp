import Foundation

/// Alan Adları listesinin bir satırı. Alt alan adları ana alan adının altında toplanır:
/// `demo.magaza.test`, listede `magaza.test` varsa onun grubundadır.
///
/// Yalnızca GÖRÜNÜM — kayıtlara yazılmaz. Liste iç içe değil DÜZDÜR: grubu değişen satır yeniden
/// yaratılmaz, açık penceresi ve süren işlemi kaybolmaz.
struct SiteRow: Identifiable {
    let domain: Domain
    let isSubdomain: Bool
    /// Grubun son satırı mı?
    let isLast: Bool

    var id: UUID { domain.id }

    /// Her alan adı, kendisini kapsayan EN KISA ada bağlanır (tek seviye). Grup, listede ilk
    /// üyesinin yerinde durur.
    static func rows(of domains: [Domain]) -> [SiteRow] {
        var groups: [[Domain]] = []     // her grubun ilki ana alan adı
        for domain in domains {
            let main = domains.filter { domain.name.hasSuffix(".\($0.name)") }
                .min { $0.name.count < $1.name.count } ?? domain
            let index = groups.firstIndex { $0[0].id == main.id } ?? groups.endIndex
            if index == groups.endIndex { groups.append([main]) }
            if main.id != domain.id { groups[index].append(domain) }
        }
        return groups.flatMap { group in
            group.enumerated().map { SiteRow(domain: $1, isSubdomain: $0 > 0, isLast: $0 == group.count - 1) }
        }
    }
}
