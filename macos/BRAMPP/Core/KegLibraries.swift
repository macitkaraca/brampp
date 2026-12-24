import Foundation

/// Kurulu bir Homebrew paketinin programları hangi kütüphaneleri istiyor, hepsi yerinde mi?
///
/// `brew upgrade X`, X'in kütüphanelerini de yükseltir ama o kütüphaneleri kullanan ÖBÜR paketlere bakmaz: MariaDB
/// ile gelen simdjson, Node.js'in aradığı `libsimdjson.36.dylib`i kaldırmış ve Node.js açılamaz olmuştu. Kimin
/// bozulacağı tahmin edilmez: yeni paketin içinde aranan dosya ya vardır ya yoktur.
///
/// `brew linkage --test` aynı şeyi söyler ama KULLANILMAZ: "geliştirici komutu"dur ve Homebrew'u kalıcı olarak
/// geliştirici kipine alır, sonraki `brew update` kararlı sürüm yerine geliştirme sürümünü çekerdi.
enum KegLibraries {

    /// Mach-O dosyasının başındaki ZORUNLU kütüphane yolları. Biri bile yoksa program hiç açılmaz. Zayıf bağlananların
    /// (`LC_LOAD_WEAK_DYLIB`) eksikliği açılmayı engellemez, sayılmaz.
    nonisolated static func required(in header: Data) -> [String] {
        let bytes = [UInt8](header)
        func word(_ at: Int) -> Int {
            at + 4 <= bytes.count ? (0..<4).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } : 0
        }
        guard word(0) == 0xFEED_FACF else { return [] }     // 64 bit; Homebrew paketleri tek mimarilidir
        var paths: [String] = [], at = 32
        for _ in 0..<word(16) {
            let command = word(at), size = word(at + 4)
            guard size >= 8, at + size <= bytes.count else { break }
            if command == 0xC || command == 0x8000_001F {   // LC_LOAD_DYLIB, LC_REEXPORT_DYLIB
                let name = at + word(at + 8)
                if name < at + size { paths.append(String(decoding: bytes[name..<(at + size)].prefix { $0 != 0 }, as: UTF8.self)) }
            }
            at += size
        }
        return paths
    }

    /// "/opt/homebrew/opt/simdjson/lib/libsimdjson.36.dylib" → "simdjson".
    nonisolated static func package(of library: String, brewPrefix base: String) -> String? {
        for root in ["\(base)/opt/", "\(base)/Cellar/"] where library.hasPrefix(root) {
            return library.dropFirst(root.count).split(separator: "/").first.map(String.init)
        }
        return nil
    }

    /// Paketin istediği, Homebrew klasöründeki kütüphaneler. Paket kurulu değilse boş.
    nonisolated static func required(by formula: String, brewPrefix base: String) -> Set<String> {
        let keg = URL(fileURLWithPath: "\(base)/opt/\(formula)").resolvingSymlinksInPath()
        guard let files = FileManager.default.enumerator(at: keg, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var found: Set<String> = []
        for case let file as URL in files {
            if ["share", "include"].contains(file.lastPathComponent), files.level == 1 { files.skipDescendants(); continue }
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            guard let start = try? handle.read(upToCount: 32), start.count == 32, start.starts(with: [0xCF, 0xFA, 0xED, 0xFE]) else { continue }
            let size = (0..<4).reduce(0) { $0 | Int(start[start.startIndex + 20 + $1]) << (8 * $1) }
            guard let commands = try? handle.read(upToCount: size) else { continue }
            found.formUnion(required(in: start + commands).filter { $0.hasPrefix(base + "/") })
        }
        return found
    }

    /// Kütüphanenin kendi paketi içindeki yolu: "lib/libsimdjson.36.dylib". Sürüm klasörüne bağlanmışsa (`Cellar/x/1.2/…`)
    /// `nil`: o klasör yükseltmeyle silinir.
    nonisolated static func pathInKeg(_ library: String, brewPrefix base: String) -> String? {
        guard library.hasPrefix("\(base)/opt/"), let name = package(of: library, brewPrefix: base) else { return nil }
        let keg = URL(fileURLWithPath: "\(base)/opt/\(name)").resolvingSymlinksInPath().path
        // Arşivde simgesel klasörün altı yazmaz: `Versions/Current/Python` orada `Versions/3.12/Python`dur.
        let file = URL(fileURLWithPath: library), folder = file.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard folder.hasPrefix(keg) else { return String(library.dropFirst("\(base)/opt/\(name)/".count)) }
        return "\(folder.dropFirst(keg.count))/\(file.lastPathComponent)".split(separator: "/").joined(separator: "/")
    }

    /// Homebrew'un indirdiği pakette hangi dosyalar var (`simdjson/5.6.0/lib/…` → `lib/…`)? Okunamıyorsa `nil`.
    static func files(inBottle path: String) async -> Set<String>? {
        guard path.contains(".bottle."), FileHelper.exists(path) else { return nil }
        let r = await Shell.runAsync("/usr/bin/tar", arguments: ["-tf", path], timeout: 60)
        guard r.isSuccess else { return nil }
        return Set(r.output.split(separator: "\n").map { $0.split(separator: "/").dropFirst(2).joined(separator: "/") })
    }

    /// Kurulu paketler. `opt`taki takma adlar (`icu4c` → `icu4c@79`) ayrı paket sayılmaz.
    nonisolated static func installed(brewPrefix base: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: "\(base)/Cellar")) ?? [])
            .filter { FileManager.default.fileExists(atPath: "\(base)/opt/\($0)") }
    }

    /// Paketin çalışırken kullandığı BÜTÜN paketler, dolaylı olanlar dâhil — kurulum makbuzundan.
    nonisolated static func dependencies(of formula: String, brewPrefix base: String) -> Set<String> {
        struct Receipt: Decodable { struct Item: Decodable { let full_name: String }; let runtime_dependencies: [Item]? }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: "\(base)/opt/\(formula)/INSTALL_RECEIPT.json")),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data) else { return [] }
        return Set((receipt.runtime_dependencies ?? []).compactMap { $0.full_name.split(separator: "/").last.map(String.init) })
    }

    /// `packages` dışında kalıp onların kütüphanelerini isteyen kurulu paketler ve istedikleri dosyalar.
    static func users(of packages: Set<String>) async -> [String: Set<String>] {
        let base = Shell.brewPrefix
        return await Task.detached(priority: .userInitiated) {
            installed(brewPrefix: base).filter { !packages.contains($0) && !dependencies(of: $0, brewPrefix: base).isDisjoint(with: packages) }
                .reduce(into: [:]) { result, name in
                    let used = required(by: name, brewPrefix: base).filter { package(of: $0, brewPrefix: base).map(packages.contains) == true }
                    if !used.isEmpty { result[name] = used }
                }
        }.value
    }

    /// Kütüphanesi yerinde olmayan bütün kurulu paketler ve eksik dosyaları.
    static func missing() async -> [String: Set<String>] {
        let base = Shell.brewPrefix
        return await Task.detached(priority: .userInitiated) {
            installed(brewPrefix: base).reduce(into: [:]) { result, name in
                let lost = required(by: name, brewPrefix: base).filter { !FileManager.default.fileExists(atPath: $0) }
                if !lost.isEmpty { result[name] = lost }
            }
        }.value
    }

    /// Bu paketlerden birini doğrudan ya da dolaylı kullananlar.
    static func dependents(on formula: String, among formulae: [String]) -> [String] {
        formulae.filter { dependencies(of: $0, brewPrefix: Shell.brewPrefix).contains(formula) }
    }

    /// `brew pin` ile sabitlenmiş mi?
    static func isPinned(_ formula: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: "\(Shell.brewPrefix)/var/homebrew/pinned/\(formula)")) != nil
    }
}
