import Foundation

/// MCP `db_query` için SQL sınırı ve istemciye verilecek betik — SAF, birim testinden geçer.
///
/// **NEDEN METİN SÜZGECİ TEK BAŞINA SINIR OLAMAZ.** Sorgu eskiden `mysql -e "<sql>"` diye
/// komut satırına yazılıyor ve önünde yalnızca bizim ayrıştırıcımız duruyordu. Üç ayrı yoldan
/// delindi, üçü de gerçek sunucuda denendi:
/// - `SELECT 1 \! <komut>` — `\!` SUNUCUNUN değil İSTEMCİNİN komutudur: yalnızca okuma izniyle
///   kullanıcının kabuğunda komut çalışıyordu.
/// - `SELECT 1--1; DROP …` — MariaDB `--`dan sonra boşluk arar, biz aramıyorduk: gerisini
///   yorum sanıp "tek ifade" diyorduk, sunucu ikisini de çalıştırıyordu. `/*M! … */` de öyle.
/// - Salt-okunur OTURUM ikinci bir ifadeyle geri açılabiliyordu.
///
/// Aynı yol Türkçe metni de bozuyordu: `Process` argümandaki `ş`yi `s` + U+0327'ye ayırır
/// (dosya adı gösterimi) ve GUI ortamında `LANG` olmadığından istemci latin1 konuşur.
///
/// **Şimdi:** kullanıcının SQL'i istemciye hiç METİN olarak ulaşmaz. Onaltılık VERİ olarak
/// standart girdiden gider, sunucu onu `PREPARE` ile derler — `PREPARE` tek ifade kabul eder,
/// yani çoklu ifadeyi bizim ayrıştırıcımız değil sunucunun kendisi reddeder.
///
/// Salt-okunur işlem bunun üstüne İKİNCİ bariyerdir, tek başına yetmez: MariaDB 13'te
/// `START TRANSACTION READ ONLY` içindeki `DROP TABLE` ÇALIŞIR (denendi — tabloyu sildi).
/// Asıl bariyer baş kelimedir ve o, sunucuya giden metnin AYNISINDAN okunur.
nonisolated enum SQLGate {

    enum Engine: String, Sendable { case mysql, postgres }

    /// Bir ifadenin istediği yetki.
    ///
    /// Bir satır güncellemek ile bir tabloyu düşürmek aynı istek değildir ve aynı bayrağa
    /// bağlanamaz: ilki `allow_write`, ikincisi ayrıca `allow_destructive` ister.
    enum Access: String, Sendable {
        /// Hiçbir şeyi değiştirmez. Bayraklar ne olursa olsun salt-okunur işlemde çalışır.
        case read
        /// Var olan tabloların SATIRLARINI değiştirir.
        case write
        /// Veri veya ŞEMA kaybettirebilir — tanınmayan her baş kelime de buraya düşer.
        case destructive
    }

    enum Verdict: Equatable, Sendable {
        /// - Parameter sql: sunucuya AYNEN gidecek metin (baştaki yorumlar ve sondaki `;` soyulmuş).
        case accepted(sql: String, access: Access, keyword: String)
        /// Hiçbir bayrakla çalıştırılmaz.
        case rejected(String)
    }

    // MARK: - Karar

    static func inspect(_ raw: String, engine: Engine) -> Verdict {
        guard !raw.unicodeScalars.contains("\u{0}") else { return .rejected("SQL içinde NUL karakteri olamaz.") }
        let sql: String
        switch stripLeadingComments(raw, engine: engine) {
        case .failure(let r): return .rejected(r.reason)
        case .success(let s): sql = trimEnd(s)
        }
        guard let keyword = headKeyword(sql) else {
            return .rejected("Boş ya da tanınmayan sorgu — SELECT, SHOW, INSERT… gibi bir komutla başlayın.")
        }

        // Dosya erişimi HAM metinde aranır: "yorum/dizge içinde" ayrımı yapan bir ayrıştırıcı
        // sunucuyla bir yerde anlaşamazsa ifade gözden kaçar. Fazladan reddetmenin bedeli bir
        // hata mesajı, kaçırmanınki kullanıcının diskidir.
        if let word = fileAccessWord(in: sql, keyword: keyword, engine: engine) {
            return .rejected("'\(word)' dosya sistemine ulaşır (ya da denetlenemeyen bir metni SQL olarak çalıştırır) "
                + "ve hiçbir bayrakla çalıştırılmaz — bir veritabanına yazma izni, diski okuma ya da yazma izni "
                + "değildir. Döküm için db_export / db_import kullanın. Kelime yalnızca METİN olarak geçiyorsa "
                + "bölerek yazın: CONCAT('LOAD_', 'FILE').")
        }

        let scan = scanCode(sql, engine: engine)
        // `/*!999999 … */` sunucuda yorumdur, `/*!50000 … */` ise çalışır: hangisinin olduğunu metinden
        // bilemeyiz. İçine açılan bir tırnak, ardından gelen `DELETE`i ayrıştırıcıdan saklıyordu.
        guard !scan.hasVersionedComment else {
            return .rejected("Çalıştırılabilir yorum (/*! … */) kullanılamaz — içindekinin çalışıp çalışmayacağı sunucu "
                + "sürümüne bağlıdır. İşaretleri kaldırıp içindekini doğrudan yazın.")
        }
        // PostgreSQL'de tek ifadeyi SUNUCU zorlamaz (`psql -c` hepsini çalıştırır): ayrıştırma
        // orada sınırın kendisidir, bu yüzden emin olunamayan metin reddedilir.
        guard scan.isComplete || engine == .mysql else {
            return .rejected("Sorgu güvenle ayrıştırılamadı — kapanmamış bir dizge, tanımlayıcı ya da yorum var, "
                + "ya da $1 gibi bir parametre içeriyor.")
        }
        // Yordam/tetikleyici gövdesi (`BEGIN …; …; END`) noktalı virgül taşır. MySQL'de geçebilir:
        // tek ifadeyi orada `PREPARE` zorlar, `END; DROP TABLE x` sunucuda sözdizimi hatasıdır.
        let isRoutine = engine == .mysql && keyword == "CREATE"
            && scan.code.range(of: "\\bBEGIN\\b", options: [.regularExpression, .caseInsensitive]) != nil
        guard !scan.hasSeparator || isRoutine else {
            if engine == .postgres, keyword == "CREATE" {      // BEGIN ATOMIC gövdesi, çok eylemli kural
                return .rejected("Gövdesinde ; olan bu tanım denetlenemiyor — fonksiyon gövdesini AS $$ … $$ içinde "
                    + "yazın ya da ifadeyi bir .sql dosyasından db_import ile uygulayın.")
            }
            return .rejected("Çoklu SQL ifadesi reddedildi — tek bir sorgu gönderin. Birden çok işlem için "
                + "tek tek çağırın; böylece her biri kendi izin denetiminden geçer.")
        }
        guard keyword != "USE" else {
            return .rejected("USE yerine 'database' argümanını kullanın — her çağrı ayrı bir bağlantıdır.")
        }
        var level = access(keyword: keyword, code: scan.code)
        if engine == .postgres, changesPostgresServer(sql, keyword: keyword, code: scan.code) { level = .destructive }
        // Gövdesine göre "yazma" denen bir ifadede silme HAM metinde de aranır: NO_BACKSLASH_ESCAPES ya da
        // ANSI_QUOTES açık bir sunucu dizgenin bizden başka yerde bittiğini düşünür. Okuma düzeyinde
        // gerekmez; oradaki yazmayı salt-okunur işlem durdurur.
        if level == .write, !["INSERT", "UPDATE", "REPLACE"].contains(keyword),
           sql.range(of: "(?<![A-Za-z_])DELETE(?![A-Za-z0-9_$])", options: [.regularExpression, .caseInsensitive]) != nil {
            level = .destructive
        }
        return .accepted(sql: sql, access: level, keyword: keyword)
    }

    /// PostgreSQL'de salt-okunur işlemin DURDURMADIĞI değişiklikler.
    ///
    /// - `EXPLAIN ANALYZE CREATE TABLE … AS` ve `… SELECT … INTO yeni` tabloyu gerçekten oluşturur;
    ///   `EXPLAIN` okuma sayıldığı için sunucu itiraz etmez.
    /// - Bağlantı kesen, ayarı yeniden yükleyen, istatistik sıfırlayan işlevler tablo değiştirmez,
    ///   bu yüzden salt-okunurluk onları görmez. Ad HAM metinde aranır (tırnaklı ad da tutsun) ve
    ///   tam yazılır: `pg_replication_slots` görünümünü okumak serbest kalmalı.
    private static func changesPostgresServer(_ sql: String, keyword: String, code: String) -> Bool {
        func has(_ text: String, _ pattern: String) -> Bool {
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if keyword == "EXPLAIN", has(code, "\\bCREATE\\b|(?<!\\b(?:INSERT|MERGE)\\s{1,9})\\bINTO\\b") { return true }
        return has(sql, "(?<![A-Za-z0-9_$])(PG_(?:TERMINATE|CANCEL)_BACKEND|PG_RELOAD_CONF|PG_ROTATE_LOGFILE|PG_SWITCH_WAL"
            + "|PG_CREATE_\\w+|PG_(?:DROP|COPY)_\\w*REPLICATION_SLOT|PG_REPLICATION_SLOT_ADVANCE"
            + "|PG_REPLICATION_ORIGIN_(?:CREATE|DROP|ADVANCE)|PG_LOGICAL_(?:EMIT_MESSAGE|SLOT_GET\\w*)|PG_STAT_RESET\\w*)"
            + "(?![A-Za-z0-9_$])")
    }

    /// Baş kelimeye göre yetki. `code`: yorum ve dizge içerikleri boşluğa çevrilmiş gövde.
    ///
    /// Gövde yalnızca başı bir şey söylemeyen ifadelerde okunur (`WITH`, `EXPLAIN ANALYZE`,
    /// `ANALYZE`, `MERGE`). `SELECT`in gövdesine BAKILMAZ: `SELECT REPLACE(url,'http:','https:')`
    /// eskiden "veri kaybettirebilir" diye reddediliyor, istemciye yıkıcı bayrağı öneriyordu.
    static func access(keyword: String, code: String) -> Access {
        func has(_ pattern: String) -> Bool {
            code.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        /// Gövdedeki en ağır veri değiştiren komut. Fonksiyon çağrısı (`REPLACE(`) ve satır
        /// kilidi (`FOR UPDATE`) sayılmaz.
        func byBody() -> Access {
            if has("\\bDELETE\\b") { return .destructive }
            if has("\\b(INSERT|REPLACE)\\b(?!\\s*\\()|\\bMERGE\\b|(?<!\\bFOR\\s{1,9})(?<!\\bKEY\\s{1,9})\\bUPDATE\\b") { return .write }
            return .read
        }
        switch keyword {
        case "SELECT", "SHOW", "TABLE", "VALUES":
            return .read
        case "WITH":
            return byBody()
        case "EXPLAIN", "DESCRIBE", "DESC":   // ANALYZE'lı biçim ifadeyi GERÇEKTEN çalıştırır
            return has("\\bANALY[SZ]E\\b") ? byBody() : .read
        case "ANALYZE":                       // MariaDB: ANALYZE [FORMAT=JSON] SELECT … (ölçümlü EXPLAIN)
            return has("^[\\s(]*ANALYZE\\s+(FORMAT\\s*=\\s*\\w+\\s+)?(SELECT|WITH|INSERT|UPDATE|REPLACE|DELETE)\\b")
                ? byBody() : .destructive
        case "INSERT", "UPDATE", "REPLACE":
            return .write
        case "MERGE":
            return has("\\bDELETE\\b") ? .destructive : .write
        default:
            return .destructive
        }
    }

    /// Dosyaya ya da işletim sistemine ulaşan kelime — varsa metindeki hâliyle.
    ///
    /// Bu denetim OKUMA ve YAZMA düzeylerinin sınırıdır; `allow_destructive` verilmiş bir
    /// istemciye karşı kum havuzu DEĞİLDİR: o düzeyde saklı yordam yazılabilir, yordam da metni
    /// parça parça birleştirip çalıştırabilir.
    static func fileAccessWord(in sql: String, keyword: String, engine: Engine) -> String? {
        var pattern: String
        switch engine {
        case .mysql:
            // Sunucu fonksiyon adını HARF DÖNÜŞTÜREREK arar: `LOAD_FıLE` (noktasız ı) dosyayı
            // okur — denendi. Her harfin yerinde ASCII dışı bir karakter de kabul edilir ki
            // hangi harfin neye eş sayıldığını bilmemiz gerekmesin. Diğerleri anahtar kelimedir
            // ve sunucu onları yalnızca ASCII olarak tanır.
            pattern = "LOAD_FILE".map { $0 == "_" ? "_" : "(?:\($0)|[^\\x00-\\x7F])\\p{M}*" }.joined()
                + "|OUTFILE|DUMPFILE|INFILE|SONAME"
            // Günlüğün yolunu değiştirip içine yazdırmak da dosya yazmaktır. Yolu OKUMAK serbest.
            if access(keyword: keyword, code: "") != .read { pattern += "|GENERAL_LOG_FILE|SLOW_QUERY_LOG_FILE" }
        case .postgres:
            // COPY … PROGRAM kabuk komutu çalıştırır; U&"…" tanımlayıcıları adları gizleyebilir.
            // query_to_xml ve benzerleri METİN olarak aldıkları sorguyu çalıştırır: dosya
            // fonksiyonunun adı parçalara bölünüp denetimden saklanabilir.
            if keyword == "COPY" { return "COPY" }
            pattern = "PG_READ_\\w*FILE|PG_LS_\\w+|PG_STAT_FILE|PG_LOGDIR_LS|PG_FILE_(?:READ|WRITE|SYNC|RENAME|UNLINK|LENGTH)"
                + "|LO_IMPORT|LO_EXPORT|U&(?=[\"'])"
                + "|QUERY_TO_XML\\w*|CURSOR_TO_XML\\w*|TS_STAT|TS_REWRITE|DBLINK\\w*|CROSSTAB\\w*|CONNECTBY|XPATH_TABLE"
        }
        // Önünde rakam ya da `$` olması kelimeyi SAKLAMAZ: `/*!50000LOAD_FILE(…)*/` dosyayı okuyordu.
        guard let r = sql.range(of: "(?<![A-Za-z_])(\(pattern))(?![A-Za-z0-9_$])",
                                options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(sql[r])
    }

    // MARK: - Ayrıştırma

    private struct Reason: Error { let reason: String }

    /// Baştaki yorumları SİLER. Sunucuya silinmiş hâli gittiği için burada bir anlaşmazlık
    /// tehlikeli olamaz: denetlenen metin ile çalışan metin aynıdır.
    private static func stripLeadingComments(_ raw: String, engine: Engine) -> Result<String, Reason> {
        var s = Array(raw.unicodeScalars)[...]
        while true {
            s = s.drop(while: isSpace)
            guard let first = s.first else { return .success("") }
            let next = s.dropFirst().first
            if isLineComment(first, next, s.dropFirst(2).first, engine) {
                s = s.drop { $0 != "\n" }
                continue
            }
            guard first == "/", next == "*" else { return .success(string(s)) }
            let body = s.dropFirst(2)
            if body.first == "!" || (body.first == "M" && body.dropFirst().first == "!") {
                return .failure(Reason(reason: "Sorgu çalıştırılabilir yorumla (/*! … */) başlayamaz."))
            }
            guard let end = indexOfPair("*", "/", in: body) else {
                return .failure(Reason(reason: "Baştaki yorum kapanmamış."))
            }
            // PostgreSQL yorumları iç içedir, MySQL'inkiler değildir: içinde yeni bir açılış
            // varsa nerede bittiği motora göre değişir.
            guard indexOfPair("/", "*", in: body[..<end]) == nil else {
                return .failure(Reason(reason: "Baştaki yorum başka bir yorum açıyor — sadeleştirin."))
            }
            s = body[(end + 2)...]
        }
    }

    private static func trimEnd(_ s: String) -> String {
        let u = Array(s.unicodeScalars)
        var end = u.count
        while end > 0, isSpace(u[end - 1]) || u[end - 1] == ";" { end -= 1 }
        return string(u[..<end])
    }

    /// Metnin başındaki komut (açılış parantezleri atlanarak), büyük harfle. Kelimenin tamamı
    /// alınır: `SELECT1` bir SELECT değildir.
    static func headKeyword(_ sql: String) -> String? {
        let rest = sql.unicodeScalars.drop { isSpace($0) || $0 == "(" }
        let word = rest.prefix(while: isIdentifier)
        guard let f = word.first, isLetter(f) else { return nil }
        return String(String.UnicodeScalarView(word)).uppercased()
    }

    /// Yorum ve dizge içerikleri boşluğa çevrilmiş gövde.
    ///
    /// Motorların kuralları FARKLIDIR ve karışırsa sonuç yanlış olur: MySQL'de `--` ancak
    /// ardından boşluk gelirse yorumdur ve `#` yorum açar; PostgreSQL'de `#` bir işleçtir, `\`
    /// yalnızca `E'…'` içinde kaçıştır, yorumlar iç içe geçer ve `$etiket$…$etiket$` dizgedir.
    ///
    /// Karakter değil SKALER üzerinde yürünür: Swift `"\r\n"`yi tek karakter sayar ve satır
    /// yorumu hiç bitmezmiş gibi görünürdü.
    static func scanCode(_ sql: String, engine: Engine)
        -> (code: String, hasSeparator: Bool, isComplete: Bool, hasVersionedComment: Bool) {
        let u = Array(sql.unicodeScalars)
        var code = String.UnicodeScalarView()
        var i = 0, complete = true, versioned = false
        /// `;` tek başına ayırıcı değildir: ardından yorumdan başka bir şey gelirse ikinci ifadedir.
        var semicolon = false, separator = false
        /// İçinde bulunulan sözcüğün başı (yoksa `nil`). `foo$$` tek bir tanımlayıcıdır, `1$$`
        /// ise sayı + dolar tırnağıdır: ikisini ayıran, sözcüğün neyle BAŞLADIĞI.
        var wordStart: Int?
        func at(_ k: Int) -> Unicode.Scalar? { k < u.count ? u[k] : nil }

        while i < u.count {
            let c = u[i]
            if isLineComment(c, at(i + 1), at(i + 2), engine) {
                while i < u.count, u[i] != "\n", !(engine == .postgres && u[i] == "\r") { i += 1 }
                code.append(" ")
            } else if c == "/", at(i + 1) == "*" {
                if engine == .mysql, at(i + 2) == "!" || (at(i + 2) == "M" && at(i + 3) == "!") { versioned = true }
                var depth = 1
                i += 2
                while i < u.count, depth > 0 {
                    if u[i] == "*", at(i + 1) == "/" { depth -= 1; i += 2 }
                    else if engine == .postgres, u[i] == "/", at(i + 1) == "*" { depth += 1; i += 2 }
                    else { i += 1 }
                }
                if depth > 0 { complete = false }
                code.append(" ")
            } else if c == "'" || c == "\"" || (c == "`" && engine == .mysql) {
                if semicolon { separator = true }
                let escapes: Bool
                switch engine {
                case .mysql:    escapes = c != "`"
                case .postgres:
                    escapes = c == "'" && wordStart == i - 1 && (u[i - 1] == "E" || u[i - 1] == "e")
                    // `1E'…'`: eski sürümler bunu `1` + kaçışlı dizge okur, yeniler hata verir.
                    if let w = wordStart, !isLetter(u[w]), u[w] != "_", u[w].value < 0x80 { complete = false }
                }
                i += 1
                var closed = false
                while i < u.count {
                    if escapes, u[i] == "\\" { i += 2; continue }
                    if u[i] == c {
                        if at(i + 1) == c { i += 2; continue }        // ikileme: '' "" ``
                        i += 1; closed = true; break
                    }
                    i += 1
                }
                if !closed { complete = false }
                // `E'a' ⏎ 'b'` tek dizgedir ve ikinci parça da KAÇIŞLI okunur. Hangi kipte
                // sürdüğünü izlemek yerine reddedilir — kimse sorguyu böyle yazmaz.
                if engine == .postgres, escapes, closed {
                    var k = i
                    while k < u.count, isSpace(u[k]) || (u[k] == "-" && at(k + 1) == "-") {
                        if u[k] == "-" { while k < u.count, u[k] != "\n", u[k] != "\r" { k += 1 } } else { k += 1 }
                    }
                    if at(k) == "'" { complete = false }
                }
                code.append(" ")
            } else if engine == .postgres, c == "$", wordStart.map({ ("0"..."9").contains(u[$0]) }) ?? true,
                      let tagEnd = dollarTagEnd(u, from: i) {
                if semicolon { separator = true }
                // `1a$$`: yeni sürümler hata verir, PostgreSQL 14 ise `1` + `a$$` adı okur — yani tırnak
                // hiç açılmaz ve içi sandığımız metin çalışır.
                if let w = wordStart, u[w..<i].contains(where: { isLetter($0) || $0 == "_" || $0.value >= 0x80 }) {
                    complete = false
                }
                let tag = u[i...tagEnd]
                i = tagEnd + 1
                var closed = false
                while i + tag.count <= u.count {
                    if u[i] == "$", u[i..<(i + tag.count)].elementsEqual(tag) { i += tag.count; closed = true; break }
                    i += 1
                }
                if !closed { complete = false; i = u.count }
                code.append(" ")
            } else {
                if c == ";" { semicolon = true } else if semicolon, !isSpace(c) { separator = true }
                if !isIdentifier(c) { wordStart = nil } else if wordStart == nil {
                    wordStart = i
                    // `$1` parametresi: `psql -c`de karşılığı yok, ardından gelen `$$` ise belirsiz.
                    if c == "$", engine == .postgres { complete = false }
                }
                code.append(c)
                i += 1
                continue
            }
            wordStart = nil
        }
        return (String(code), separator, complete, versioned)
    }

    /// `$$` ya da `$etiket$` açılışının son `$` konumu; dolar tırnağı değilse `nil`.
    private static func dollarTagEnd(_ u: [Unicode.Scalar], from i: Int) -> Int? {
        var k = i + 1
        while k < u.count, u[k] != "$" {
            guard isIdentifier(u[k]), !(k == i + 1 && ("0"..."9").contains(u[k])) else { return nil }
            k += 1
        }
        return k < u.count ? k : nil
    }

    private static func isLineComment(_ a: Unicode.Scalar, _ b: Unicode.Scalar?, _ c: Unicode.Scalar?,
                                      _ engine: Engine) -> Bool {
        if engine == .mysql, a == "#" { return true }
        guard a == "-", b == "-" else { return false }
        return engine == .postgres || c == nil || c!.value <= 0x20
    }

    private static func isSpace(_ s: Unicode.Scalar) -> Bool { s.value <= 0x20 || s.value == 0xA0 || s.value == 0xFEFF }
    private static func isLetter(_ s: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(s) || ("A"..."Z").contains(s)
    }
    private static func isIdentifier(_ s: Unicode.Scalar) -> Bool {
        isLetter(s) || ("0"..."9").contains(s) || s == "_" || s == "$" || s.value >= 0x80
    }
    private static func string<C: Collection>(_ s: C) -> String where C.Element == Unicode.Scalar {
        var v = String.UnicodeScalarView(); v.append(contentsOf: s); return String(v)
    }
    private static func indexOfPair(_ a: Unicode.Scalar, _ b: Unicode.Scalar,
                                    in s: ArraySlice<Unicode.Scalar>) -> Int? {
        guard s.count > 1 else { return nil }
        return (s.startIndex..<(s.endIndex - 1)).first { s[$0] == a && s[$0 + 1] == b }
    }

    // MARK: - MySQL/MariaDB betiği

    /// Yazma sonrasında etkilenen satır sayısını taşıyan son satırın işareti.
    static let rowCountMarker = "brampp-rowcount"

    /// İstemcinin standart girdisine verilecek betik. TAMAMI ASCII'dir ve kullanıcının
    /// SQL'inden tek bir karakter içermez: istemci onu komut olarak yorumlayamaz (`\!`),
    /// karakter kümesi ya da ayrıştırıcı kuralı da değiştiremez.
    ///
    /// Satır sınırı burada DEĞİL, istemcinin çıktısı okunurken uygulanır (`readLimit`):
    /// `sql_select_limit` saklı işlevlerin içindeki imleçleri de keser — `SELECT toplam()`
    /// sessizce yanlış sayı döndürüyordu — ve `EXPLAIN`e gerçek sorgunun planını göstermez.
    static func mysqlScript(sql: String, access: Access, timeoutSeconds: Int, isMariaDB: Bool) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(sql.utf8.count * 2)
        for b in sql.utf8 { bytes.append(digits[Int(b >> 4)]); bytes.append(digits[Int(b & 15)]) }
        let hex = String(decoding: bytes, as: UTF8.self)
        var lines = ["SET @brampp_sql = CONVERT(X'\(hex)' USING utf8mb4);"]
        // İstemci öldürülse bile SUNUCUDAKİ sorgu sürer; sınırı sunucu da bilmeli.
        lines.append(isMariaDB ? "SET SESSION max_statement_time = \(timeoutSeconds);"
                               : "SET SESSION max_execution_time = \(timeoutSeconds * 1000);")
        if access == .read { lines.append("START TRANSACTION READ ONLY;") }
        lines.append("PREPARE brampp_stmt FROM @brampp_sql;")
        lines.append("EXECUTE brampp_stmt;")
        if access != .read {
            lines.append("SELECT '\(rowCountMarker)', ROW_COUNT(), LAST_INSERT_ID(), @@warning_count;")
            lines.append("COMMIT;")      // autocommit'i kapalı bir sunucuda yazım bağlantıyla birlikte giderdi
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Sonuç

    /// Tek bir hücrenin ve bütün yanıtın üst sınırı (karakter).
    static let cellLimit = 8_000, responseLimit = 60_000

    /// Okumada istemciden alınacak en çok çıktı: LIMIT'siz bir SELECT milyonlarca satırı belleğe
    /// çekmesin. +2: sütun adları ve "daha var" diyebilmek için bir satır. Yazma KESİLMEZ.
    static func readLimit(rows: Int, separator: UInt8 = 0x0A) -> Shell.OutputLimit {
        .init(lines: rows + 2, bytes: 8_000_000, separator: separator)
    }

    /// İstemcinin sekmeyle ayrılmış, KIRPILMAMIŞ çıktısını (ilk satır sütun adları) yanıta çevirir.
    /// `--batch` değerlerdeki satır sonu ve sekmeyi kaçırdığından her satır TEK kayıttır.
    /// - Parameter cut: çıktı `readLimit`te kesildi mi.
    static func renderMySQL(_ stdout: String, access: Access, rowLimit: Int, cut: Bool = false) -> String {
        // Skaler üzerinden bölünür: `\r` ile biten bir değer, satır sonuyla TEK karakter olurdu.
        // Yalnızca SON boş parça düşer — boş metinli bir satır da sonuçtur ("0 satır" değildir).
        var lines = stdout.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last?.isEmpty == true { lines.removeLast() }

        var summary = ""
        if access != .read, let last = lines.last, last.hasPrefix(rowCountMarker + "\t") {
            lines.removeLast()
            if lines.last?.hasPrefix(rowCountMarker + "\t") == true { lines.removeLast() }      // başlığı
            let f = last.components(separatedBy: "\t").dropFirst().map { Int($0) ?? 0 }
            if f.count == 3 {
                if f[0] >= 0 { summary = "\(f[0]) satır etkilendi" }
                if f[1] > 0  { summary += (summary.isEmpty ? "" : ", ") + "son eklenen id: \(f[1])" }
                if f[2] > 0  { summary += (summary.isEmpty ? "" : ", ") + "\(f[2]) uyarı (SHOW WARNINGS bağlantıyla kapandı)" }
            }
        }
        guard let header = lines.first else {
            return summary.isEmpty ? (access == .read ? "0 satır" : "Çalıştırıldı.") : summary
        }
        return table(header, lines.dropFirst().map { $0.components(separatedBy: "\t") }, rowLimit: rowLimit,
                     cut: cut, summary: summary)
    }

    /// psql'in hizalanmamış çıktısındaki alan ve kayıt ayraçları. Hizalı çıktı bütün satırları en
    /// geniş hücreye kadar boşlukla doldurur: 30 bin karakterlik tek bir hücre yanıtı boşluğa boğup
    /// hiç satır bırakmıyordu. Çok satırlı hücre de birkaç satır sayılıyordu.
    static let pgField = "\u{1F}", pgRecord = "\u{1E}"

    /// psql çıktısını yanıta çevirir. Son kayıt ayracından sonrası veri değildir: `(3 rows)` ve
    /// `INSERT 0 3` gibi komut etiketi.
    static func renderPostgres(_ stdout: String, rowLimit: Int, cut: Bool = false) -> String {
        var records = stdout.components(separatedBy: pgRecord)
        let tail = cut ? "" : records.removeLast().components(separatedBy: "\n")
            .filter { !$0.isEmpty && $0.range(of: "^\\(\\d+ rows?\\)$", options: .regularExpression) == nil }
            .joined(separator: "\n")
        if records.last?.isEmpty == true { records.removeLast() }
        guard let header = records.first else { return tail.isEmpty ? "Çalıştırıldı." : tail }
        // Satır sonu ve sekme, MariaDB yanıtındaki gibi kaçırılır: bir satır, bir kayıt.
        let rows = records.dropFirst().map { record in
            record.components(separatedBy: pgField).map {
                $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
                    .replacingOccurrences(of: "\t", with: "\\t")
            }
        }
        return table(header.replacingOccurrences(of: pgField, with: "\t"), rows, rowLimit: rowLimit, cut: cut, summary: tail)
    }

    /// Sütun adları, en çok `rowLimit` satır, kaç satır olduğu ve varsa özet.
    private static func table(_ header: String, _ rows: [[String]], rowLimit: Int, cut: Bool, summary: String) -> String {
        var out = [header], size = header.count, shown = 0
        for row in rows.prefix(rowLimit) {
            let line = row.map(clip).joined(separator: "\t")
            guard size + line.count <= responseLimit || shown == 0 else { break }
            out.append(line); size += line.count + 1; shown += 1
        }
        if shown < rows.count || cut {
            let why = shown < rowLimit ? "yanıt çok uzadı — daha az sütun seçin ya da LIMIT kullanın"
                                       : "daha fazla satır var — max_rows ile artırın ya da LIMIT/OFFSET kullanın"
            out.append("(ilk \(shown) satır; \(why))")
        } else {
            out.append("(\(shown) satır)")
        }
        if !summary.isEmpty { out.append(summary) }
        return out.joined(separator: "\n")
    }

    private static func clip(_ cell: String) -> String {
        cell.count <= cellLimit ? cell : cell.prefix(cellLimit) + "…[+\(cell.count - cellLimit) karakter]"
    }

    /// İstemcinin hata çıktısından kullanıcıya yarayan satır.
    ///
    /// İstemci başarısız ifadeyi de basar ve "at line 5" der; ikisi de BİZİM betiğimize aittir
    /// ve sorguyu yazana yalnızca yanlış yer gösterir. Döküm uygulanırken ise satır numarası
    /// dosyanındır ve aranan şeyin ta kendisidir (`keepLine`).
    static func mysqlError(_ stderr: String, keepLine: Bool = false) -> String {
        let lines = stderr.components(separatedBy: "\n")
        guard let i = lines.firstIndex(where: { $0.hasPrefix("ERROR ") }) else {
            return lines.filter { !$0.contains("Deprecated program name") && !$0.isEmpty }.joined(separator: "\n")
        }
        let text = lines[i...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return keepLine ? text : text.replacingOccurrences(of: #"^(ERROR \d+ \(\w+\)) at line \d+:"#, with: "$1:",
                                                           options: .regularExpression)
    }
}
