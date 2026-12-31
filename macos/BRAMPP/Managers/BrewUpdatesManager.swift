import SwiftUI
import Combine

/// Homebrew sürüm denetimi ve SEÇİLEN paketlerin yükseltilmesi. İki giriş noktası (Hizmetler
/// sekmesi, Ayarlar → Homebrew) aynı akışı kullanır: denetle → planı göster → yükselt.
/// Yorumlama `Core/BrewUpdates.swift` içinde ve saftır; MariaDB adımları `+MariaDB` dosyasında.
@MainActor
final class BrewUpdatesManager: BaseManager {

    @Published private(set) var managed: [BrewUpdates.Package] = []
    @Published private(set) var related: [BrewUpdates.Package] = []
    @Published private(set) var other:   [BrewUpdates.Package] = []
    /// Hizmet kimliği → bekleyen sürüm.
    @Published private(set) var byService: [String: BrewUpdates.Package] = [:]
    @Published private(set) var isChecking = false
    @Published private(set) var isPlanning = false
    @Published private(set) var isUpgrading = false
    @Published private(set) var lastCheck: Date?
    /// Son denetim neden tamamlanamadı. Doluyken eldeki liste eski olabilir; "güncel" DENMEZ.
    @Published private(set) var checkError: String?
    /// Kullanıcının işaretledikleri. Denetim yenilenince temizlenir — bayat bir seçim,
    /// artık listede olmayan bir paketi yükseltmeye çalışırdı.
    @Published var selection: Set<String> = []

    /// İndirilen paketlerin içeriği ("simdjson 5.6.0" → dosyaları); plan her yinelendiğinde yeniden okunmasın.
    private var bottles: [String: Set<String>] = [:]

    var total: Int { managed.count + related.count + other.count }
    var hasAnything: Bool { total > 0 }
    var isBusy: Bool { isChecking || isPlanning || isUpgrading }

    // MARK: - Denetim

    /// Paket listesini yeniler ve neyin eski olduğuna bakar. Hiçbir şeyi yükseltmez.
    ///
    /// `brew update` ŞART: uygulama `HOMEBREW_NO_AUTO_UPDATE` ile çalıştığından `brew outdated`
    /// yeni sürümleri tek başına öğrenmez ve haftalarca "güncel" derdi. Yenileme başarısızsa
    /// (çevrimdışı, silinmiş bir tap) eldeki listeyle devam edilir ama bu SÖYLENİR.
    func check(services: [Service]) async {
        guard !isBusy, Shell.isBrewInstalled else { return }
        isChecking = true
        defer { isChecking = false }
        log("$ brew update && brew outdated", type: .command)
        let r = await Shell.runAsync(Shell.brewBin, arguments: ["update"], timeout: 300)
        checkError = r.isSuccess ? nil : BrewUpdates.reason(output: r.output, error: r.error)
        await reload(services: services)
        if let checkError { log(key: "log.brew.checkFailed", args: [checkError], type: .warning) }
    }

    private func reload(services: [Service]) async {
        let out = await Shell.runAsync(Shell.brewBin, arguments: ["outdated", "--formula", "--json=v2"], timeout: 120)
        // Bozuk önbellekte brew hata basıp yine de 0 ile, boş listeyle bitebiliyor.
        guard out.isSuccess, let packages = BrewUpdates.parseOutdated(out.output),
              !(packages.isEmpty && out.error.contains("Error:")) else {
            checkError = BrewUpdates.reason(output: "", error: out.error)
            return
        }
        selection = []

        let kegs  = Self.kegs(of: services)
        let names = BrewUpdates.managedNames(services: services).union(kegs.values.map(\.formula))
        // Bağımlılıklar TEK çağrıda alınır; formül başına ayrı `brew deps` çalıştırmak
        // onlarca süreç doğurur ve denetimi saniyelerden dakikalara çıkarırdı.
        //
        // Yalnızca KURULU yönetilen formüller sorulur: katalogda 27 ad var, tipik bir
        // makinede 8'i kurulu. Kurulu olmayanı sormak hem boşuna iş hem de brew'un
        // "bunlar gerçek çalışma zamanı bağımlılıkları değil" uyarısını tetikliyor.
        //
        // `--installed` BAYRAĞI VERİLMEZ — ölçüldü: o bayrakla dönen 47 adın hiçbiri
        // güncellenebilir paketlerle kesişmiyor, bayraksız dönen 65 adın 18'i kesişiyor
        // (`apr-util` dahil). Yani bayrak tam da gruplamak istediğimiz bağımlılıkları
        // eliyor ve hepsi "diğer" kutusuna düşüyordu.
        var deps: Set<String> = []
        let askable = Set(kegs.values.map(\.formula))
        if !askable.isEmpty {
            let d = await Shell.runAsync(Shell.brewBin, arguments: ["deps", "--union", "--formula"] + askable.sorted(),
                                         timeout: 120)
            deps = BrewUpdates.parseDeps(d.output)
            // Homebrew'dan kaldırılmış tek bir formül (`node@18`) ortak yanıtı BOŞ bırakır.
            for name in d.isSuccess ? [] : askable {
                let one = await Shell.runAsync(Shell.brewBin, arguments: ["deps", "--formula", name], timeout: 60)
                deps.formUnion(BrewUpdates.parseDeps(one.output))
            }
        }
        // Güvenilmeyen bir depodan (tap) kurulmuş paketi `brew outdated` SESSİZCE listeden çıkarır.
        for name in Set(kegs.values.compactMap { PathConfig.tapFormula($0) }) {
            let r = await Shell.runAsync(Shell.brewBin, arguments: ["outdated", "--formula", name], timeout: 60)
            if r.error.contains("untrusted tap") {
                checkError = String(format: Localizer.shared.t("svc.upd.untrusted"), name, "brew trust --formula \(name)")
            }
        }

        let split = BrewUpdates.split(packages, managed: names, dependencies: deps)
        managed = split.managed
        related = split.related
        other   = split.other
        byService = services.reduce(into: [:]) { result, service in
            result[service.id] = kegs[service.id].flatMap { BrewUpdates.update(for: service, keg: $0, in: packages) }
        }
        lastCheck = Date()

        log(key: "log.brew.checked",
            args: ["\(packages.count)", "\(managed.count)"],
            type: packages.isEmpty ? .success : .info)
    }

    /// Kurulu hizmetlerin gösterdiği paketler: hizmet kimliği → formül ve sürüm.
    static func kegs(of services: [Service]) -> [String: PathConfig.Keg] {
        services.reduce(into: [:]) { $0[$1.id] = PathConfig.installedKeg($1.brewName ?? $1.id) }
    }

    // MARK: - Plan

    /// Yükseltmenin NELERE dokunacağını sorar; hiçbir şeyi değiştirmez. `nil`: paketler denetimden
    /// sonra başka yoldan güncellenmiş, liste yenilendi.
    func plan(_ names: [String], serviceManager: ServiceManager) async -> BrewUpdates.Plan? {
        isPlanning = true
        defer { isPlanning = false }

        let services = serviceManager.services
        let known = managed + related + other
        let asked = known.filter { names.contains($0.name) && PathConfig.installedKeg($0.formula)?.version != $0.latest }
        guard !asked.isEmpty else {
            await reload(services: services)
            return nil
        }

        let kegs = Self.kegs(of: services)
        func isAffected(_ service: Service, by packages: [BrewUpdates.Package]) -> Bool {
            kegs[service.id].map { BrewUpdates.update(for: service, keg: $0, in: packages) != nil } ?? false
        }

        func display(_ package: BrewUpdates.Package) -> String { services.first { isAffected($0, by: [package]) }?.name ?? package.name }

        // Kütüphanesi değişince açılamayacak olan da listeye girer; onunla gelenler başkasını bozabilir, yeniden bakılır.
        var names = asked.map(\.name), added: [BrewUpdates.Package] = []
        var preview = BrewUpdates.Preview(), broken: Set<String> = [], unverified: Set<String> = []
        for _ in 0..<8 {
            switch await self.preview(names) {
            case .failure(let problem):
                return BrewUpdates.Plan(names: names, displayNames: asked.map(display), packages: asked, obstacle: .previewFailed(problem.reason))
            case .success(let found): preview = found
            }
            (broken, unverified) = await casualties(of: asked + preview.packages)
            let rescued = known.filter { broken.contains($0.formula) && !names.contains($0.name) }
            guard !rescued.isEmpty else { break }
            names += rescued.map(\.name)
            added += rescued
        }

        var plan = BrewUpdates.Plan(names: names, displayNames: asked.map(display))
        let formulae = Set(asked.map(\.formula))
        plan.builtFromSource = preview.builtFromSource
        plan.isPartial = !formulae.isSubset(of: preview.packages.map(\.formula))
        plan.packages = asked + preview.packages.filter { !formulae.contains($0.formula) }
        plan.added = added.map(display)
        plan.casualties = broken.subtracting(plan.packages.map(\.formula)).sorted().map { formula in
            let package = BrewUpdates.Package(name: formula, current: "", latest: "")
            let affected = KegLibraries.dependents(on: formula, among: kegs.values.map(\.formula))
            return .init(name: display(package), isPinned: KegLibraries.isPinned(formula),
                         services: services.filter { kegs[$0.id].map { affected.contains($0.formula) } == true }.map(\.name))
        }
        plan.unverified = unverified.sorted().map { display(.init(name: $0, current: "", latest: "")) }

        let touched = services.filter { isAffected($0, by: plan.packages) }
        plan.restarts = touched.filter { $0.status == .running }.map(\.name)
        // Çalışan Node.js / Python / .NET siteleri: paketleri değişince silinen klasörden çalışmayı
        // sürdürür ve henüz yüklemedikleri ilk modülde hata verirlerdi.
        let changing = Set(plan.packages.map(\.formula))
        plan.restarts += await NativeProcessManager.runningApps()
            .filter { $0.isOurs && $0.runtimes.contains { changing.contains($0.formula) } }.map(\.domain.name)
        plan.includesMariaDB = touched.contains { $0.id == "mariadb" }
            || (plan.isPartial && known.contains { $0.formula == "mariadb" })

        if let lost = BrewUpdates.replacement(by: plan.packages, services: services, kegs: kegs) {
            plan.obstacle = lost
        } else if let pinned = plan.packages.first(where: { KegLibraries.isPinned($0.formula) }) {
            plan.obstacle = .pinned(pinned.formula)
        } else if plan.includesMariaDB, let reason = await Self.mariaDBProblem() {
            plan.obstacle = .mariaDBUnreachable(reason)
        }
        return plan
    }

    private struct PreviewFailure: Error { let reason: String }

    /// Bu adlar yükseltilince değişecek HER paket.
    private func preview(_ names: [String]) async -> Result<BrewUpdates.Preview, PreviewFailure> {
        var whole = BrewUpdates.Preview(), asked: Set<String> = [], next = names
        while !next.isEmpty {
            let r = await Shell.runAsync(Shell.brewBin, arguments: ["upgrade", "--dry-run", "--formula"] + next, timeout: 180)
            guard r.isSuccess else { return .failure(PreviewFailure(reason: BrewUpdates.reason(output: r.output, error: r.error))) }
            let part = BrewUpdates.parsePreview(r.output)
            whole.packages += part.packages.filter { package in !whole.packages.contains { $0.name == package.name } }
            whole.builtFromSource += part.builtFromSource.filter { !whole.builtFromSource.contains($0) }
            asked.formUnion(next)
            next = part.dependents.filter { !asked.contains($0) }       // onların bağımlılıkları ancak böyle görünür
        }
        return .success(whole)
    }

    /// Bu paketler değişince kütüphanesi yerinde olmayacak kurulu paketler.
    ///
    /// Kütüphanenin yeni paketi İNDİRİLİR (yükseltme onu zaten indirecekti; kurulu hiçbir şey değişmez) ve aranan dosya
    /// içinde mi diye bakılır. Yalnızca başkasının kullandığı kütüphaneler indirilir.
    private func casualties(of packages: [BrewUpdates.Package]) async -> (broken: Set<String>, unverified: Set<String>) {
        let base = Shell.brewPrefix, changing = packages.filter { !$0.current.isEmpty }
        let users = await KegLibraries.users(of: Set(changing.map(\.formula)))
        let wanted = Set(users.values.joined().compactMap { KegLibraries.package(of: $0, brewPrefix: base) })
        let libraries = changing.filter { wanted.contains($0.formula) && bottles["\($0.name) \($0.latest)"] == nil }
        if !libraries.isEmpty {
            log("$ brew fetch --formula \(libraries.map(\.name).joined(separator: " "))", type: .command)
            _ = await Shell.runAsync(Shell.brewBin, arguments: ["fetch", "--formula"] + libraries.map(\.name), timeout: 300)
            for library in libraries {
                let path = await Shell.runAsync(Shell.brewBin, arguments: ["--cache", "--formula", library.name], timeout: 60).output
                bottles["\(library.name) \(library.latest)"] = await KegLibraries.files(inBottle: path)
            }
        }
        var broken: Set<String> = [], unverified: Set<String> = []
        for (formula, files) in users {
            for file in files {
                guard let library = changing.first(where: { $0.formula == KegLibraries.package(of: file, brewPrefix: base) }) else { continue }
                guard let path = KegLibraries.pathInKeg(file, brewPrefix: base) else { broken.insert(formula); continue }
                guard let contents = bottles["\(library.name) \(library.latest)"] else { unverified.insert(formula); continue }
                if !contents.contains(path) { broken.insert(formula) }
            }
        }
        return (broken, unverified.subtracting(broken))
    }

    /// Paketi yükseltmeden yalnızca tabloları uyarlayan plan: `brew upgrade` Terminal'den
    /// yapılmışsa sunucu yeni, tablolar eski kalır.
    func tablesPlan() async -> BrewUpdates.Plan? {
        isPlanning = true
        defer { isPlanning = false }
        var plan = BrewUpdates.Plan(names: [], includesMariaDB: true)
        if let reason = await Self.mariaDBProblem() { plan.obstacle = .mariaDBUnreachable(reason) }
        else if let keg = PathConfig.installedKeg("mariadb"), await !Self.mariaDBRuns(keg) { plan.restarts = ["MariaDB"] }
        return plan
    }

    // MARK: - Yükseltme

    /// Planı uygular; ilerleme kurulum penceresinde görünür.
    ///
    /// Paketler ADIYLA verilir: argümansız `brew upgrade` makinedeki HER paketi yükseltirdi.
    func upgrade(_ plan: BrewUpdates.Plan, serviceManager: ServiceManager) async {
        guard !isUpgrading, plan.obstacle == nil else { return }
        isUpgrading = true
        defer { isUpgrading = false }

        let title = plan.names.isEmpty ? Localizer.shared.t("brewup.run.tablesTitle")
                                       : String(format: Localizer.shared.t("brewup.run.title"), plan.label)
        await serviceManager.runInInstallWindow(title: title) {
            let ok = await self.perform(plan, window: serviceManager)
            serviceManager.note(ok ? "✅ " + Localizer.shared.t("brewup.run.done")
                                   : "❌ " + Localizer.shared.t("brewup.run.doneWithProblems"))
            if !plan.names.isEmpty {
                self.log(key: ok ? "log.brew.upgraded" : "log.brew.upgradeFailed", args: [plan.label], type: ok ? .success : .error)
            }
            return ok
        }
        if !plan.names.isEmpty { await reload(services: serviceManager.services) }
    }

    private func perform(_ plan: BrewUpdates.Plan, window: ServiceManager) async -> Bool {
        await window.refreshStatusLight()       // Terminal'den durdurulmuş bir hizmeti biz başlatmayalım
        func isUp(_ service: Service) -> Bool { (service.status == .running || service.isStarting) && !service.isStopping }
        let wasRunning = Set(window.services.filter(isUp).map(\.id))
        window.stoppedOnRequest = []            // …yükseltme sürerken durdurulanı da
        let installed = PathConfig.installedKegs()

        var backup: MariaDBBackup?
        if plan.includesMariaDB {
            backup = await backUpMariaDB(window: window)
            if backup == nil { return false }   // hiçbir şeye dokunulmadı
        }

        let before = Self.kegs(of: window.services)
        var ok = true
        if !plan.names.isEmpty {
            log(key: "log.brew.upgrading", args: [plan.names.joined(separator: " ")], type: .command)
            let missing = await KegLibraries.missing()      // önceden bozuk olan bu yükseltmenin işi değildir
            window.note("\n▶ " + Localizer.shared.t("brewup.run.packages"))
            // Onay planda alındı; brew bir kez daha sormasın.
            let r = await window.streamInstallLog("HOMEBREW_NO_ASK=1 \(Shell.quote(Shell.brewBin)) upgrade --formula "
                                                  + plan.names.map(Shell.quote).joined(separator: " "))
            if !r.isSuccess {
                ok = false
                window.note("❌ " + String(format: Localizer.shared.t("brewup.run.packagesFailed"), Int(r.exitCode)))
            }
            ok = await reportBroken(plan, since: missing, window: window) && ok
            window.note("")
        }

        // Çıkış kodu kimin yükseldiğini söylemez: bir paketin hatası öbürlerini durdurmaz ve
        // listede olmayan bağımlı paketler de yükselir. Ölçüt, kurulu sürümün değişmiş olması.
        let after = Self.kegs(of: window.services)
        // Yükseltme sürerken başlatılan da eski sürümle açılmıştır.
        func runsOld(_ service: Service) -> Bool {
            before[service.id] != after[service.id] && (wasRunning.contains(service.id) || isUp(service))
        }
        // TAM yeniden başlarken durdurulanın `stop`u bizim `run`ımızdan önce gitmiş olabilir: son söz kullanıcının.
        func stopIfAsked(_ service: Service) {
            if window.stoppedOnRequest.contains(service.id) { window.stopService(service, alerts: false) }
        }
        for service in window.services where service.id != "mariadb" && runsOld(service)
            && !window.stoppedOnRequest.contains(service.id) {
            switch await restart(service, window: window) {
            case .done:     break
            case .rejected: ok = false
            case .failed where window.stoppedOnRequest.contains(service.id): break
            case .failed:
                ok = false
                window.note("❌ " + String(format: Localizer.shared.t("brewup.run.restartFailed"), service.name))
            }
            stopIfAsked(service)
        }
        if let service = window.services.first(where: { $0.id == "mariadb" }), let keg = after["mariadb"],
           plan.includesMariaDB || runsOld(service) {
            let done = await finishMariaDB(service, keg: keg, changed: before["mariadb"] != keg, backup: backup, window: window)
            ok = done && ok
            stopIfAsked(service)        // durdurulmuşsa yalnızca tabloları için açılmıştı
        }

        // Siteler en sonda: açılırken veritabanına bağlanıyor olabilirler. Liste de ŞİMDİ okunur — yedek ya da
        // indirme sürerken açılan site eski kurulumdan çalışır. Paketini bu yükseltme değiştirmediyse dokunulmaz:
        // onay penceresinde adı yoktu.
        func isReplaced(_ keg: PathConfig.Keg) -> Bool {
            let now = PathConfig.installedKeg(keg.formula)
            return now != keg && now != installed[keg.formula]
        }
        let apps = plan.names.isEmpty ? [] : await NativeProcessManager.runningApps()
        for app in apps where app.runtimes.contains(where: isReplaced) {
            guard app.isOurs else {
                window.note(String(format: Localizer.shared.t("brewup.run.appElsewhere"), app.domain.name))
                continue
            }
            guard await NativeProcessManager.isWrapperAlive(app.domain) else { continue }      // sırası gelmeden durduruldu
            window.note("▶ " + String(format: Localizer.shared.t("brewup.run.restarting"), app.domain.name))
            let answers = await NativeProcessManager.start(domain: app.domain)
            window.note(String(format: Localizer.shared.t(answers ? "brewup.run.appRestarted" : "brewup.run.appSlow"), app.domain.name))
        }
        return ok
    }

    /// Bu yükseltmeyle açılamaz hâle gelenleri ve çaresini yazar. Sonuç çıkış kodundan değil dosyalardan okunur: indirme
    /// yarıda kalmış, brew bir paketi atlamış olabilir. Pencerede önceden yazılmış olan hata sayılmaz.
    private func reportBroken(_ plan: BrewUpdates.Plan, since old: [String: Set<String>], window: ServiceManager) async -> Bool {
        let text = Localizer.shared, waiting = Set((managed + related + other).map(\.formula)), kegs = Self.kegs(of: window.services)
        var ok = true
        for (formula, files) in await KegLibraries.missing().sorted(by: { $0.key < $1.key }) {
            let lost = files.subtracting(old[formula] ?? [])
            guard !lost.isEmpty else { continue }
            let service = window.services.first { kegs[$0.id]?.formula == formula }?.name ?? formula
            let isForeseen = plan.casualties.contains { $0.name == service }
            let hint = KegLibraries.isPinned(formula) ? "brewup.run.brokenPinned" : waiting.contains(formula) ? "brewup.run.brokenWaiting" : "brewup.run.brokenNoNewer"
            window.note((isForeseen ? "⚠️ " : "❌ ")
                + String(format: text.t("brewup.run.broken"), service, lost.map { ($0 as NSString).lastPathComponent }.sorted().joined(separator: ", "))
                + " " + String(format: text.t(hint), formula))
            ok = ok && isForeseen
        }
        return ok
    }

    enum RestartOutcome {
        case done
        /// Yeni sürüm ayar dosyasını kabul etmedi; ESKİ süreç çalışmaya devam ediyor.
        case rejected
        /// Durdurulamadı ya da zamanında yanıt vermedi.
        case failed
    }

    /// Yükseltme ikiliyi değiştirir, ÇALIŞAN süreç eskisini tutmaya devam eder.
    ///
    /// Ayar dosyası denetimden geçmiyorsa eski süreç DURDURULMAZ: site ayakta kalır ve kullanıcı
    /// dosyayı düzeltip kendisi yeniden başlatır. Denetim nadiren boşuna uyarabilir (MariaDB'nin
    /// `INSTALL SONAME` ile eklenmiş bir eklentisinin ayarı); bedeli elle bir yeniden başlatmadır.
    func restart(_ service: Service, window: ServiceManager) async -> RestartOutcome {
        if let problem = await Self.configurationProblem(of: service) {
            window.note("❌ " + String(format: Localizer.shared.t("brewup.run.configRejected"), service.name, problem))
            return .rejected
        }
        window.note("▶ " + String(format: Localizer.shared.t("brewup.run.restarting"), service.name))
        guard await window.restartAndWait(service) else { return .failed }
        window.note("✅ " + String(format: Localizer.shared.t("brewup.run.restarted"), service.name))
        return .done
    }

    /// Kurulu ikilinin ayar dosyası hakkındaki şikâyeti; sorun yoksa ya da denetimi yoksa `nil`.
    static func configurationProblem(of service: Service) async -> String? {
        guard let command = BrewUpdates.configurationCheck(serviceID: service.id, brewPrefix: Shell.brewPrefix) else { return nil }
        let r = await Shell.runAsync(command[0], arguments: Array(command.dropFirst()), timeout: 30)
        guard !r.isSuccess else { return nil }
        if r.isTimeout { return Localizer.shared.t("svc.configCheckTimeout") }
        return Diagnostics.failureReason(in: r.error.isEmpty ? r.output : r.error) ?? "\(r.exitCode)"
    }
}

extension BrewUpdates.Plan {
    /// "MariaDB, Apache"; üçten fazlaysa "5 paket".
    var label: String {
        displayNames.count > 3 ? String(format: Localizer.shared.t("brewup.count"), displayNames.count)
                               : displayNames.joined(separator: ", ")
    }
}
