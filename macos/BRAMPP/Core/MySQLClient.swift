import Foundation

/// MariaDB/MySQL'e hangi araçla, hangi kullanıcıyla bağlanılacağı. MCP araçları ile sürüm
/// yükseltmesi AYNI bağlantıyı kullanır.
struct MySQLClient {

    /// İstemcinin tam yolu. Döküm ve yükseltme araçları da aynı klasördedir.
    let client: String
    let login: [String]
    /// Sunucunun bildirdiği sürüm: "13.0.2-MariaDB".
    var serverVersion = ""
    /// Çıktı beklediğimiz biçimde mi. Değilse ifade HİÇ çalıştırılmaz.
    var isParsable = false

    var isMariaDB: Bool { serverVersion.localizedCaseInsensitiveContains("mariadb") }

    enum ConnectionError: Error {
        case clientMissing
        /// Sunucunun ya da istemcinin kendi iletisi; boş olabilir.
        case refused(String)

        var isAccessDenied: Bool {
            if case .refused(let message) = self { return message.contains("ERROR 1045") }
            return false
        }
    }

    /// Kullanıcının my.cnf'indeki `[mysql]` görünüm seçenekleri çıktıyı bozmasın. `loose-`:
    /// seçeneği tanımayan istemci sürümü hata vermez. `silent`, `verbose` ve `one-database`
    /// komut satırından KAPATILAMAZ; onları `connect` yoklamada yakalar.
    private static let plainOutput = ["--batch", "--binary-mode", "--column-names", "--delimiter=;"]
        + ["table", "vertical", "auto-vertical-output", "html", "xml", "raw", "force",
           "show-warnings", "column-type-info"].map { "--loose-\($0)=0" }

    /// Önce root + TCP (BRAMPP'in yapılandırdığı erişim), olmazsa oturum kullanıcısı + unix
    /// socket (`localhost`; yazılmazsa `~/.my.cnf`teki sunucuya gidilirdi). Kullanıcı ÖNCE
    /// yoklanır, iş SONRA TEK KEZ yapılır.
    ///
    /// Eski `mysql -u root … 2>/dev/null || mysql -u <ben> …` kalıbı sorgudaki HER hatada
    /// ikinci kullanıcıya geçiyordu: yanlış yazılmış bir sütun adı, ajana "Access denied"
    /// diye dönüyordu.
    static func connect() async -> Result<MySQLClient, ConnectionError> {
        guard let path = PathConfig.mysqlClient else { return .failure(.clientMissing) }
        var firstError = ""
        for login in [["-u", "root", "-h", "127.0.0.1"], ["-u", NSUserName(), "-h", "localhost"]] {
            var client = MySQLClient(client: path, login: login)
            let r = await client.run(.data(Data("SELECT VERSION() AS brampp;\n".utf8)), timeout: 10)
            if r.isSuccess {
                let lines = r.output.components(separatedBy: "\n")
                client.isParsable    = lines.count == 3 && lines[0] == "brampp"     // ad, sürüm, sondaki boş parça
                client.serverVersion = client.isParsable ? lines[1] : r.output
                return .success(client)
            }
            if firstError.isEmpty { firstError = SQLGate.mysqlError(r.error) }
        }
        return .failure(.refused(firstError))
    }

    /// Betiği istemcinin STANDART GİRDİSİNE verir — hiçbir SQL komut satırına yazılmaz
    /// (gerekçe: `SQLGate`). `--binary-mode` istemcinin kendi komutlarını (`\!`, `source`…)
    /// kapatır; `--default-character-set` GUI ortamının dilinden bağımsız olarak UTF-8 konuşturur.
    ///
    /// `limit` verilirse satırlar akıtılır (`--quick`) ve sınıra ulaşınca bağlantı kapatılır.
    func run(_ input: Shell.Input, database: String? = nil,
             timeout: TimeInterval, limit: Shell.OutputLimit? = nil) async -> Shell.Result {
        var args = login + ["--connect-timeout=3", "--default-character-set=utf8mb4"] + Self.plainOutput
        if limit != nil { args.append("--quick") }
        if let database { args += ["-D", database] }
        return await Shell.runAsync(client, arguments: args, timeout: timeout, input: input,
                                    trim: false, limit: limit)
    }

    /// Tek sütunluk bir sorgunun satırları; sorgu çalışmazsa `nil`.
    func column(_ sql: String) async -> [String]? {
        let r = await run(.data(Data((sql + ";\n").utf8)), timeout: 60)
        guard r.isSuccess, isParsable else { return nil }
        return r.output.components(separatedBy: "\n").dropFirst().filter { !$0.isEmpty }
    }

    /// Sunucunun kendi şemaları dışındaki veritabanları.
    func databases() async -> [String]? {
        await column("SELECT SCHEMA_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME NOT IN "
                     + "('information_schema','performance_schema','mysql','sys') ORDER BY 1")
    }

    // MARK: root Erişimi

    enum RootAccess: Equatable {
        case open
        /// root'un parolası var ve kaldırılmasına izin verilmedi: hiçbir şey değişmedi.
        case hasPassword
        case failed(String)
    }

    /// root, TCP üzerinden PAROLASIZ girebiliyor mu — phpMyAdmin ve VS Code'un ihtiyacı budur.
    /// `--no-defaults`: `~/.my.cnf`teki bir parola sonucu değiştirmesin.
    static func isRootOpen() async -> Bool {
        guard let path = PathConfig.mysqlClient else { return false }
        return await Shell.runAsync(path, arguments: ["--no-defaults", "-u", "root", "--password=", "-h", "127.0.0.1",
                                                      "--connect-timeout=3", "-e", "SELECT 1"], timeout: 10).isSuccess
    }

    /// root'u TCP üzerinden PAROLASIZ açar. Parolası varsa yalnızca `removingPassword` ile silinir:
    /// o parolayla bağlanan siteler ve araçlar kopar, bunu kullanıcı seçer.
    static func openRoot(removingPassword: Bool) async -> RootAccess {
        if await isRootOpen() { return .open }
        let client: MySQLClient
        switch await connect() {
        case .failure(.clientMissing):       return .failed("\(Shell.brewPrefix)/opt/mariadb/bin/mariadb")
        case .failure(.refused(let reason)): return .failed(reason)
        case .success(let connected):        client = connected
        }
        guard client.isParsable else { return .failed("my.cnf [mysql]: silent / verbose / one-database") }
        // root olarak bağlanabilmek parolasız olduğunu GÖSTERMEZ: parola `~/.my.cnf`ten gelmiş olabilir.
        // Parola başka bir adresteki root'ta da olabilir (`root@%`): yeni bir `root@localhost` onun önüne geçer.
        let account = await client.run(.data(Data(
            "SELECT Priv FROM mysql.global_priv WHERE User = 'root';\n".utf8)), timeout: 30)
        guard account.isSuccess else { return .failed(SQLGate.mysqlError(account.error)) }
        let rows = account.output.components(separatedBy: "\n").dropFirst().filter { !$0.isEmpty }
        if !removingPassword, rows.contains(where: hasPassword) { return .hasPassword }

        let r = await client.run(.data(Data("""
            GRANT ALL PRIVILEGES ON *.* TO 'root'@'localhost' \
            IDENTIFIED VIA mysql_native_password USING PASSWORD('') WITH GRANT OPTION;

            """.utf8)), timeout: 30)
        return r.isSuccess ? .open : .failed(SQLGate.mysqlError(r.error))
    }

    /// `Priv`: tek giriş yöntemi en üstte, birden çoğu `auth_or` içindedir. Yeni kurulum parola
    /// yerine "invalid" yazar. Okunamayan kayıt parolalı sayılır.
    static func hasPassword(_ priv: String) -> Bool {
        guard let account = try? JSONSerialization.jsonObject(with: Data(priv.utf8)) as? [String: Any] else { return true }
        return ([account] + (account["auth_or"] as? [[String: Any]] ?? [])).contains {
            !["", "invalid"].contains($0["authentication_string"] as? String ?? "")
        }
    }

    /// Kurulumun oluşturduğu `test` veritabanı duruyor ve BOŞ mu; sorgulanamazsa `nil`. İçinde
    /// bir şey varsa kullanıcınındır.
    func hasEmptyTestDatabase() async -> Bool? {
        await column("""
            SELECT (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 'test') \
            + (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'test') \
            + (SELECT COUNT(*) FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'test') \
            FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = 'test'
            """).map { $0 == ["0"] }
    }

    /// İstemciyle AYNI kurulumun başka bir aracı: `mariadb-dump`, `mariadb-upgrade`.
    func tool(_ name: String) -> String { "\((client as NSString).deletingLastPathComponent)/\(name)" }

    /// Dökümün yazamadıkları. Hiçbiri kalan her şeyin yazılmasını engellemez (`--force`);
    /// başka HER hata dökümü başarısız yapar.
    struct DumpGaps: Equatable {
        /// Silinmiş bir tabloya bakan görünümler — sunucunun iletileri.
        var skipped: [String] = []
        /// Geçmişi işlem numarasıyla tutulan sürümlü tablolar; güncel satırları yazılır.
        var history: [String] = []
        /// `mysql.proc` eski sürümden kalma (`mariadb-upgrade` çalıştırılmamış): sunucu yordamları okuyamıyor.
        var routines = false
        var fatal: [String] = []

        init(_ messages: String) {
            // Uyarı hata değildir: parolasız root'la bağlanınca araç HER dökümde bir `WARNING:` satırı yazar.
            for line in messages.components(separatedBy: "\n")
            where !line.isEmpty && !line.lowercased().hasPrefix("warning: ") {
                if line.contains("(1356)") { skipped.append(line) }
                else if line.contains("Cannot use --dump-history"), case let parts = line.components(separatedBy: "`"), parts.count > 2 {
                    history.append(parts[1])
                }
                else if line.contains("(1805)"), line.contains("mysql.proc") { routines = true }
                else { fatal.append(line) }
            }
        }
    }

    /// Kurulu döküm aracı sürümlü tabloların geçmişini yeni sunucuya DOĞRU taşıyor mu (11.5+).
    ///
    /// 11.5, geçerli satırların bitiş damgasını 2038'den 2106'ya aldı: eski damgayla yazılmış bir
    /// geçmiş yeni sunucuya yüklenince tablo BOŞ görünür. Damgayı çeviren `--update-history` daha
    /// eski araçlarda yok, `--dump-history` ise 10.11 öncesinde tanınmıyor bile.
    func canDumpHistory() async -> Bool {
        await runTool("mariadb-dump", ["--help"]).output.contains("--update-history")
    }

    /// Bir veritabanının tam dökümü — tablolar, görünümler, yordamlar, tetikleyiciler, olaylar ve
    /// `history` ise sürümlü tabloların geçmişi (`canDumpHistory`).
    ///
    /// `--skip-add-locks`: `LOCK TABLES`, varsayılanı bir sıradan (`nextval`) gelen tabloyu geri
    /// yüklenemez yapar; tutarlılığı zaten `--single-transaction` sağlar.
    func dump(_ database: String, to file: String, history: Bool) async -> (result: Shell.Result, gaps: DumpGaps) {
        let r = await writeDump(["--single-transaction", "--routines", "--triggers", "--events", "--force",
                                 "--skip-add-locks"] + (history ? ["--dump-history", "--update-history"] : []),
                                of: ["--", database], to: file)
        guard !r.isSuccess else { return (r, DumpGaps("")) }
        let gaps = DumpGaps(r.error)
        guard gaps.fatal.isEmpty, gaps != DumpGaps(""), Self.isComplete(file) else {
            return (Shell.Result(output: "", error: gaps.fatal.isEmpty ? r.error : gaps.fatal.joined(separator: "\n"),
                                 exitCode: r.exitCode), gaps)
        }
        return (Shell.Result(output: "", error: "", exitCode: 0), gaps)
    }

    /// Kullanıcılar, parolalar ve yetkiler. `--insert-ignore`: her sunucuda zaten bulunan `root`,
    /// geri yüklemeyi ilk satırda durdurmasın.
    func dumpUsers(to file: String) async -> Shell.Result {
        await writeDump(["--system=users", "--insert-ignore"], of: [], to: file)
    }

    /// Yordamların HAM tablosu — `DumpGaps.routines` olduğunda onların tek kopyası.
    func dumpRoutines(to file: String) async -> Shell.Result { await writeDump([], of: ["--", "mysql", "proc"], to: file) }

    private func writeDump(_ options: [String], of what: [String], to file: String) async -> Shell.Result {
        // Kullanıcının my.cnf'indeki `[client]` ayarı dökümü de bağlar: `default-character-set=utf8`
        // emojileri SESSİZCE `?` yapar. `--comments`: bitiş satırı da oradan kapatılmış olabilir.
        let r = await runTool("mariadb-dump", ["--default-character-set=utf8mb4", "--comments"] + options
                                              + ["--result-file=\(file)"] + what)
        guard r.isSuccess, !Self.isComplete(file) else { return r }
        return Shell.Result(output: "", error: r.error.isEmpty ? "mariadb-dump: \(file)" : r.error, exitCode: 1)
    }

    /// Tam bir döküm `-- Dump completed` satırıyla biter.
    private static func isComplete(_ file: String) -> Bool {
        FileHelper.readTail(file, bytes: 200).contains("\n-- Dump completed")
    }

    /// Adlar komut satırına değil BETİĞE yazılır: `Process` argümanı ayrıştırır ve `ş` ile
    /// başlayan bir veritabanı "Unknown database" olur.
    private func runTool(_ name: String, _ arguments: [String]) async -> Shell.Result {
        let words = [tool(name)] + login + arguments
        let script = "exec " + words.map(Shell.quote).joined(separator: " ") + " </dev/null\n"
        return await Shell.runAsync("/bin/bash", arguments: ["-s"], timeout: 6 * 3600, input: .data(Data(script.utf8)))
    }
}
