import Foundation

/// Apache'nin çalışma kipi (MPM) — SAF metin işleri, dosyaya dokunmaz.
///
/// HTTP/2 yalnızca iş parçacıklı kiplerde (`event`, `worker`) çalışır. Homebrew'un Apache'si `prefork` ile
/// gelir: modül yüklü olsa da HTTP/2'yi sessizce kapatır.
enum ApacheConf {

    static func servesHTTP2(_ conf: String) -> Bool {
        loads("http2_module", conf) && !loads("mpm_prefork_module", conf)
    }

    /// `prefork` yerine `event` kipini açar, eksikse HTTP/2 modülünü de. Hepsi TEK yazımda değişmeli:
    /// iki kip birden yüklü olursa Apache başlamaz.
    static func enablingHTTP2(_ conf: String) -> String {
        var lines = conf.components(separatedBy: "\n")
        func enable(_ module: String) {
            guard !loads(module, lines.joined(separator: "\n")) else { return }
            let line = "LoadModule \(module) lib/httpd/modules/mod_\(module.replacingOccurrences(of: "_module", with: "")).so"
            if let i = lines.firstIndex(where: { parse($0)?.module == module }) { lines[i] = line }
            else { lines.insert(line, at: lines.firstIndex { parse($0) != nil } ?? 0) }
        }
        if loads("mpm_prefork_module", conf) {
            lines = lines.map { parse($0).map { $0.module == "mpm_prefork_module" && $0.isActive } == true ? "#" + $0 : $0 }
            enable("mpm_event_module")
        }
        enable("http2_module")
        return lines.joined(separator: "\n")
    }

    private static func loads(_ module: String, _ conf: String) -> Bool {
        conf.components(separatedBy: "\n").contains { parse($0).map { $0.isActive && $0.module == module } ?? false }
    }

    /// `LoadModule x …` ya da yoruma alınmış hâli.
    private static func parse(_ line: String) -> (module: String, isActive: Bool)? {
        let words = line.replacingOccurrences(of: "#", with: " ").split(whereSeparator: \.isWhitespace)
        guard words.count > 2, words[0].lowercased() == "loadmodule" else { return nil }
        return (String(words[1]), !line.trimmingCharacters(in: .whitespaces).hasPrefix("#"))
    }
}
