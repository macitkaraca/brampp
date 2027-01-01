import Foundation

/// Adminer: BRAMPP'ın denediği sürüm, eklentisi ve görünümü. Klasördeki dosyaların hepsini BRAMPP yazar.
enum Adminer {
    /// Yenisine geçmeden önce eklentinin güvenlik kuralı ve görünüm o sürümde denenmeli.
    static let version = "6.3.4"
    static let checksum = "97c850d110c9b3207ccdea5f83c6314f2e4faacff2607e9d9d143ac89a826b70"
    static let address = "https://github.com/vrana/adminer/releases/download/v\(version)/adminer-\(version).php"

    static var installedVersion: String? {
        guard let text = FileHelper.readString(PathConfig.adminerFile),
              let range = text.range(of: #"(?<=@version )[0-9.]+"#, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    static var isOutdated: Bool {
        guard let installedVersion else { return false }
        return installedVersion.compare(version, options: .numeric) == .orderedAscending
    }

    /// Yeni sürümü yanına indirir, resmî özetiyle karşılaştırır ve yerine koyar. Başarısızsa kurulu olan aynen kalır.
    static var installScript: String {
        let file = Shell.quote(PathConfig.adminerFile), new = Shell.quote(PathConfig.adminerFile + ".new")
        return """
        curl -fL# -o \(new) \(address) && echo "\(checksum)  "\(new) | shasum -a 256 -c - >/dev/null && mv \(new) \(file) && echo "✅ Adminer \(version)" && exit
        code=$?; rm -f \(new); exit $code
        """
    }

    /// GÜVENLİK, `brampp.php`deki kural gevşetilmemeli. Adminer boş parolayı reddeder, BRAMPP'ın kurduğu PostgreSQL ise
    /// parolasızdır. MariaDB'ye hiç izin verilmez, onu phpMyAdmin yönetir. İnternetteki bir sayfa, tarayıcıya Adminer'e istek gönderterek root olarak SQL çalıştırabiliyordu (5.5.1'de üç
    /// tarayıcıda denendi). İki kural bunu kapatır:
    /// - Boş parola yalnız localhost'ta ve Adminer'in kendi isteğinde geçer. `/adminer` bütün sitelerde açılır, tarayıcı ise
    ///   `Sec-Fetch-Site`ı HTTPS olmayan siteye göndermez, localhost'a hep gönderir.
    /// - Başka siteden gelen istek Adminer'e ulaşmaz. Adminer reddettiği isteğin SQL'ini giriş formunda saklayabiliyordu.
    ///
    /// phpMyAdmin görünümü: oubrecht-com/Adminer-phpMyAdmin-Style (Apache 2.0, `adminer-theme-LICENSE.txt`).
    static let plugins = ["brampp", "database-tree", "double-click", "edit-back", "logo-home", "nav-icons", "pma-lang", "top-links"]

    /// Eklentileri ve görünümü yazar. Adminer onları her istekte okur, sunucuyu yeniden yüklemek gerekmez.
    /// Görünüm Adminer 6 içindir; güncellenmemiş Adminer'e yalnızca giriş eklentisi yazılır.
    static func sync() {
        guard PathConfig.isAdminerInstalled else { return }
        FileHelper.createDirectory("\(PathConfig.adminerDir)/adminer-plugins")
        for (name, path) in plugins.map({ ("\($0).php", "adminer-plugins/\($0).php") }) + [("adminer.css", "adminer.css")]
            where !isOutdated || name == "brampp.php" {
            let target = "\(PathConfig.adminerDir)/\(path)"
            guard let text = resource(name), FileHelper.readString(target) != text else { continue }
            FileHelper.write(text, to: target)
        }
    }

    static func resource(_ name: String) -> String? {
        Bundle.main.url(forResource: name, withExtension: nil).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}
