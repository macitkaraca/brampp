import Foundation
import Combine
import Network

// MARK: - HTTP Ayrıştırma Modelleri

/// Ayrıştırılmış minimal HTTP/1.1 isteği.
private struct HTTPRequest {
    let method: String
    /// Sorgu dizesi ayıklanmış yol (ör. "/mcp")
    let path: String
    /// Başlık adları KÜÇÜK HARFE indirgenmiş (HTTP başlıkları harf duyarsızdır)
    let headers: [String: String]
    let body: Data
}

/// Biriken tampondan istek çıkarma sonucu.
private enum HTTPParseResult {
    /// Başlıklar veya gövde henüz tamamlanmadı — okumaya devam
    case incomplete
    /// İstek satırı okunamadı — 400
    case invalid
    case request(HTTPRequest)
}

/// Bir aracın sonucu — JSON-RPC katmanı bunu uygun yanıta çevirir.
///
/// `Error` uyumu yalnızca `Result<Domain, ToolOutcome>` ile erken çıkış yapabilmek
/// içindir (`resolveDomain`); hiçbir yerde `throw` edilmez.
private enum ToolOutcome: Error {
    /// Başarılı sonuç metni (isError: false)
    case text(String)
    /// Araç çalıştı ama işlem başarısız (isError: true)
    case failure(String)
    /// Argüman eksik/geçersiz → JSON-RPC -32602
    case invalidParams(String)
}

/// Bir MCP aracının tam künyesi: JSON şeması + erişim alanı + ek açıklamalar.
///
/// Şema ve izin AYNI kayıtta tutulur — ayrı bir izin tablosu olsaydı yeni bir araç
/// eklenip tabloya yazılmayı unutulduğunda araç sessizce KORUMASIZ kalırdı.
private struct ToolSpec {
    let name: String
    /// `annotations.title` — insan-okur kısa ad
    let title: String
    let description: String
    let inputSchema: [String: Any]

    /// Aracın bağlı olduğu erişim alanı (Ayarlar → MCP → Erişim İzinleri)
    let scope: MCPScope
    /// true → çalıştırmak için alanda YAZMA izni gerekir; false → OKUMA yeter
    let needsWrite: Bool

    /// `annotations.readOnlyHint` — ortamda hiçbir değişiklik yapmaz.
    /// `needsWrite`ten AYRI tutulur: `db_query` okuma izniyle çalışır ama
    /// `allow_write=true` ile yazabildiğinden salt-okunur DEĞİLDİR.
    let readOnly: Bool
    /// `annotations.destructiveHint` — geri alınamaz veya kesinti yaratan etki
    let destructive: Bool
    /// `annotations.idempotentHint` — aynı argümanlarla tekrar çağırmak ek etki yaratmaz
    let idempotent: Bool

    init(_ name: String, title: String, description: String,
         schema: [String: Any], scope: MCPScope, needsWrite: Bool,
         readOnly: Bool? = nil, destructive: Bool = false, idempotent: Bool = true) {
        self.name        = name
        self.title       = title
        self.description = description
        self.inputSchema = schema
        self.scope       = scope
        self.needsWrite  = needsWrite
        self.readOnly    = readOnly ?? !needsWrite
        self.destructive = destructive
        self.idempotent  = idempotent
    }

    /// Verilen ayarlarla bu araç çağrılabilir mi?
    func isPermitted(in settings: AppSettings) -> Bool {
        let level = scope.permission(in: settings)
        return needsWrite ? level.allowsWrite : level.allowsRead
    }

    /// MCP `tools/list` girdisi
    var json: [String: Any] {
        let annotations: [String: Any] = [
            "title":           title,
            "readOnlyHint":    readOnly,
            "destructiveHint": destructive,
            "idempotentHint":  idempotent
        ]
        return [
            "name":        name,
            "description": description,
            "inputSchema": inputSchema,
            "annotations": annotations
        ]
    }
}

// MARK: - MCPServer

/// BRAMPP içi MCP (Model Context Protocol) sunucusu.
///
/// Claude gibi yapay zekâ araçları, BRAMPP'in CANLI manager'ları üzerinden alan adı,
/// servis ve veritabanı işlemleri yapabilsin diye 127.0.0.1'e bağlı minimal bir
/// HTTP/JSON-RPC uç noktası (`POST /mcp`) yayınlar. Tüm araçlar doğrudan
/// `DomainManager`/`ServiceManager` çağırdığından değişiklikler arayüze anında yansır.
///
/// Taşıma katmanı MCP "streamable-http" profilinin DURUMSUZ (stateless) biçimidir:
/// oturum üretilmez (`Mcp-Session-Id` yok), her istek tek yanıtla kapanır.
@MainActor
final class MCPServer: ObservableObject {

    // MARK: - Yayınlanan Durum

    @Published var isRunning = false
    /// Son başlatma hatası (port dolu, izin yok…) — Ayarlar ekranında gösterilir
    @Published var lastError: String? = nil

    private var listener: NWListener?

    /// Bir dinleyici nesnesi CANLI mı?
    ///
    /// Port meşgulken listener `.waiting` durumunda bekler: `isRunning` false'tur ama
    /// nesne yaşar ve port serbest kalınca kendi kendine `.ready` olur. Bu durumda
    /// yeniden başlatmak hiçbir şey kazandırmaz, yalnızca her tazeleme turunda bir
    /// "durduruldu" satırı üretir.
    var hasActiveListener: Bool { listener != nil }
    /// Gerçekten dinlenen port — Ayarlar bunu gösterir (istenen port geçersizse
    /// varsayılana düşülür ve arayüz gerçek adresi göstermelidir).
    @Published private(set) var port: Int = 8765

    /// Kabul edilmiş açık bağlantılar — stop() hepsini kapatır (listener.cancel()
    /// yalnızca yeni kabulü durdurur, teslim edilmiş bağlantıları değil).
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    /// Bağlantı başına OKUMA zaman aşımı sayaçları — istek tamamlanınca iptal edilir.
    private var readTimeouts: [ObjectIdentifier: Task<Void, Never>] = [:]

    // MARK: - Manager Bağları

    /// Manager'ların sahibi AppState'tir; MCPServer yalnızca ödünç kullanır → ZAYIF referans
    /// (aksi halde AppState ↔ MCPServer arasında güçlü döngü oluşurdu).
    private weak var serviceManager: ServiceManager?
    private weak var domainManager: DomainManager?
    private weak var consoleStore: ConsoleStore?
    private weak var tunnelManager: TunnelManager?

    // MARK: - Sabitler

    /// NWListener/NWConnection geri çağrılarının koştuğu kuyruk (MainActor DEĞİL).
    private static let queue = DispatchQueue(label: "com.brampp.mcp", qos: .userInitiated)

    /// Tek bir isteğin kabul edilebilir en büyük boyutu (başlık + gövde) — 1 MB.
    private static let maxRequestBytes = 1_048_576

    /// Aynı anda açık tutulabilecek en fazla bağlantı (boşta bekleyenler birikmesin).
    private static let maxConnections = 32

    /// Bağlantı başına İSTEK OKUMA süresi — bu süre içinde TAM istek gelmezse kapatılır.
    /// İstek ayrıştırıldıktan sonra sayaç iptal edilir (uzun süren araç çağrıları kesilmesin).
    private static let connectionTimeout = 30

    /// `update_domain` web sunucusu değişiminde silinen vhost'un geri-alma izleme süresi.
    /// Doğrulama zinciri (mkcert + bağımlılık başlatma + configtest) dakikayı bulabilir.
    private static let rollbackWatchSeconds: TimeInterval = 180

    /// Konuşulabilen MCP protokol sürümleri — istemcininki listedeyse AYNEN yankılanır.
    private static let knownProtocolVersions: Set<String> = ["2024-11-05", "2025-03-26", "2025-06-18"]
    private static let defaultProtocolVersion = "2025-06-18"

    /// Sunucu sürümü — bundle'dan okunur (MARKETING_VERSION ile otomatik senkron)
    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1"
    }

    // MARK: - Kurulum

    /// Canlı manager'ları enjekte eder. AppState.bootstrapManagers() içinde çağrılır.
    func configure(serviceManager: ServiceManager,
                   domainManager: DomainManager,
                   consoleStore: ConsoleStore,
                   tunnelManager: TunnelManager) {
        self.serviceManager = serviceManager
        self.domainManager  = domainManager
        self.consoleStore   = consoleStore
        self.tunnelManager  = tunnelManager
    }

    /// Konsola ÇEVRİLEBİLİR satır yaz — metin gösterim anında çözülür.
    /// Anahtar/argüman kuralları: Core/L10nLog.swift.
    private func log(key: String, args: [String] = [], type: ConsoleEntryType = .info) {
        consoleStore?.log(key: key, args: args, type: type)
    }

    // MARK: - Başlat / Durdur

    /// Sunucuyu verilen portta başlatır. Zaten çalışıyorsa önce durdurulur.
    func start(port requestedPort: Int) {
        stop()

        // Ayrıcalıklı portlar (<1024) root ister; geçersiz değerde varsayılana dön
        let resolved = (1024...65_535).contains(requestedPort) ? requestedPort : 8765
        port = resolved

        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(resolved)) else {
            lastError = "Geçersiz port: \(requestedPort)"
            isRunning = false
            return
        }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // YALNIZCA loopback'e bağlan — sunucu ağdan erişilebilir OLMAMALI
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: nwPort)

        do {
            let newListener = try NWListener(using: parameters)

            // Durum geri çağrısı ağ kuyruğunda koşar → MainActor'a atla.
            // `self.listener === l` kontrolü ŞART: durdurulup yeniden başlatılan bir
            // sunucuda ESKİ listener'ın gecikmeli `.cancelled` olayı, yeni listener
            // `.ready` olduktan SONRA gelip isRunning'i yanlışlıkla false yapardı.
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                Task { @MainActor in
                    guard let self, let l = newListener, self.listener === l else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.lastError = nil
                        self.log(key: "log.mcp.listening", args: ["\(self.port)"], type: .success)
                    case .failed(let error):
                        self.isRunning = false
                        self.lastError = error.localizedDescription
                        self.log(key: "log.mcp.startFailed", args: [error.localizedDescription], type: .error)
                        l.cancel()
                        self.listener = nil
                    case .waiting(let error):
                        // Port meşgul olabilir — hata gösterilir, listener beklemeye devam eder
                        self.lastError = error.localizedDescription
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self else { connection.cancel(); return }
                    self.accept(connection)
                }
            }

            listener  = newListener
            lastError = nil
            newListener.start(queue: Self.queue)
        } catch {
            listener  = nil
            isRunning = false
            lastError = error.localizedDescription
            log(key: "log.mcp.startFailed", args: [error.localizedDescription], type: .error)
        }
    }

    /// Sunucuyu durdurur. Çalışmıyorsa sessizce döner (log kirletmez).
    func stop() {
        // Kabul edilmiş bağlantılar da kapatılmalı: NWListener.cancel() yalnızca YENİ
        // bağlantı kabulünü durdurur; teslim edilmiş bağlantılar bağımsız yaşar ve
        // "kapalı" görünen sunucu üzerinden araç çağrısı işlemeye devam ederdi.
        let open = connections.values
        connections.removeAll()
        for timeout in readTimeouts.values { timeout.cancel() }
        readTimeouts.removeAll()
        for c in open { c.cancel() }

        guard let current = listener else {
            isRunning = false
            return
        }
        listener = nil
        current.cancel()
        isRunning = false
        log(key: "log.mcp.stopped", type: .info)
    }

    // MARK: - Bağlantı Yaşam Döngüsü

    private func accept(_ connection: NWConnection) {
        // Eşzamanlı bağlantı tavanı: veri göndermeyen istemciler sınırsız birikmesin
        guard connections.count < Self.maxConnections else {
            connection.cancel()
            return
        }
        connections[ObjectIdentifier(connection)] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                connection.cancel()
                Task { @MainActor in self?.forget(connection) }
            default:
                break
            }
        }
        connection.start(queue: Self.queue)
        // Okuma zaman aşımı: hiç (ya da yarım) veri gönderen bağlantı süresiz askıda kalmasın.
        // YALNIZCA istek gövdesi tamamlanana kadar geçerlidir — bkz. disarmReadTimeout.
        let key = ObjectIdentifier(connection)
        readTimeouts[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.connectionTimeout))
            guard !Task.isCancelled, let self, self.connections[key] != nil else { return }
            connection.cancel()
            self.forget(connection)
        }
        receive(on: connection, buffer: Data())
    }

    /// İstek TAM olarak ayrıştırıldığında okuma zaman aşımını iptal eder.
    ///
    /// Sayaç eskiden KOŞULSUZ işliyordu: `create_domain` gibi mkcert + yönetici onayı +
    /// configtest zinciri çalıştıran bir araç 30 sn'yi aşınca bağlantı kapanıyor, istemci
    /// yanıtı ALAMIYOR ama işlem ZATEN yapılmış oluyordu (alan adı oluşmuş, ajan habersiz).
    /// Artık yalnızca "istek hâlâ okunuyor" evresini sınırlar; yanıt yazımı beklenir.
    private func disarmReadTimeout(for connection: NWConnection) {
        readTimeouts.removeValue(forKey: ObjectIdentifier(connection))?.cancel()
    }

    /// Bağlantıyı kayıttan düşürür (kapandığında veya zaman aşımında).
    private func forget(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        readTimeouts.removeValue(forKey: key)?.cancel()
        connections.removeValue(forKey: key)
    }

    /// Veriyi `\r\n\r\n` görünene ve Content-Length kadar gövde birikene dek toplar.
    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            var accumulated = buffer
            if let data, !data.isEmpty { accumulated.append(data) }
            if error != nil { connection.cancel(); return }

            let snapshot = accumulated
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                switch MCPServer.parse(snapshot) {
                case .request(let request):
                    // İstek eksiksiz okundu → okuma sayacı burada durur; araç çağrısı
                    // ne kadar sürerse sürsün yanıt istemciye ulaşabilsin.
                    self.disarmReadTimeout(for: connection)
                    await self.respond(to: request, on: connection)
                case .invalid:
                    self.disarmReadTimeout(for: connection)
                    MCPServer.send(400, body: nil, on: connection)
                case .incomplete:
                    // Karşı taraf yazmayı bitirdiyse istek eksik demektir
                    if isComplete { connection.cancel(); return }
                    guard snapshot.count <= MCPServer.maxRequestBytes else {
                        MCPServer.send(413, body: nil, on: connection)
                        return
                    }
                    self.receive(on: connection, buffer: snapshot)
                }
            }
        }
    }

    // MARK: - Yönlendirme

    private func respond(to request: HTTPRequest, on connection: NWConnection) async {
        // DNS rebinding önlemi: tarayıcıdan gelen isteklerde Origin bulunur; yerel
        // olmayan bir köken, kötü niyetli bir sayfanın localhost'a sızmaya çalıştığını
        // gösterir. Origin YOKSA (CLI/MCP istemcisi) istek kabul edilir.
        // Host TAM eşleşmeli — hasPrefix ile "http://localhost.saldirgan.com" filtreyi
        // aşıyordu (saldırgan böyle bir alan adını 127.0.0.1'e çözdürüp tüm araç setini
        // kurbanın tarayıcısından çağırabilirdi).
        if let origin = request.headers["origin"], !Self.isLoopbackOrigin(origin) {
            send403(on: connection)
            return
        }
        // Host başlığı da aynı ölçüte tabi: rebinding'de Host da saldırganın adını taşır.
        if let host = request.headers["host"], !Self.isLoopbackHost(host) {
            send403(on: connection)
            return
        }

        // Parçalı (chunked) gövde ÇÖZÜLMEZ: ayrıştırıcı yalnızca Content-Length'e bakar,
        // bu yüzden böyle bir istek BOŞ GÖVDELİ görünür ve istemci sebebini anlamadan
        // -32700 ("JSON ayrıştırılamadı") alırdı. Nedenini söyleyerek açıkça reddet.
        // ("identity" tek istisnadır: hiçbir kodlama uygulanmadığı anlamına gelir.)
        if let encoding = request.headers["transfer-encoding"],
           encoding.trimmingCharacters(in: .whitespaces).lowercased() != "identity" {
            Self.send(501, body: Self.textBody(
                "Transfer-Encoding desteklenmiyor (\(encoding)) — isteği Content-Length "
                + "başlığıyla, parçalanmamış tek gövde olarak gönderin."),
                      contentType: "text/plain; charset=utf-8", on: connection)
            return
        }

        // Tarayıcıdan GET ile açıldığında (Accept: text/html) kurulum sayfası gösterilir.
        // MCP istemcileri "application/json, text/event-stream" gönderdiğinden bu daldan
        // ETKİLENMEZ — onlar için aşağıdaki protokol davranışı (POST / 405) aynen sürer.
        let wantsHTML = (request.headers["accept"] ?? "").contains("text/html")
        let setupPaths: Set<String> = ["/mcp", "/mcp/", "/"]
        if request.method == "GET", wantsHTML, setupPaths.contains(request.path) {
            // Kurulum sayfası TÜM araçları gösterir: burası uygulamanın tanıtımıdır,
            // izin süzmesi yalnızca MCP protokolüne (tools/list + tools/call) uygulanır.
            let page = MCPSetupPage.html(port: port,
                                         toolNames: Self.allToolNames(),
                                         languageCode: Localizer.shared.language.effectiveCode)
            Self.send(200, body: Self.textBody(page),
                      contentType: "text/html; charset=utf-8", on: connection)
            return
        }

        guard request.path == "/mcp" else {
            Self.send(404, body: Self.textBody("Bulunamadı — MCP uç noktası: POST /mcp"),
                      contentType: "text/plain; charset=utf-8", on: connection)
            return
        }

        switch request.method {
        case "POST":
            let (status, payload) = await handleJSONRPC(body: request.body)
            Self.send(status, body: payload,
                      contentType: payload == nil ? nil : "application/json", on: connection)
        default:
            // GET dahil diğer metotlar: bu sunucu SSE akışı sunmaz (durumsuz profil)
            Self.send(405, body: Self.textBody("Yalnızca POST desteklenir"),
                      contentType: "text/plain; charset=utf-8", on: connection)
        }
    }

    private func send403(on connection: NWConnection) {
        Self.send(403, body: Self.textBody("Origin reddedildi — yalnızca yerel kökenler kabul edilir"),
                  contentType: "text/plain; charset=utf-8", on: connection)
    }

    // MARK: - JSON-RPC 2.0

    /// - Returns: (HTTP durum kodu, gövde) — bildirimlerde gövde `nil` (202).
    private func handleJSONRPC(body: Data) async -> (Int, Data?) {
        guard let object = try? JSONSerialization.jsonObject(with: body) else {
            return (200, Self.encode(Self.rpcError(id: NSNull(), code: -32700, message: "JSON ayrıştırılamadı")))
        }
        guard let message = object as? [String: Any] else {
            return (200, Self.encode(Self.rpcError(id: NSNull(), code: -32600,
                                                   message: "Toplu (batch) istek desteklenmiyor")))
        }

        let id = message["id"]
        // Bildirim (id yok / null) — notifications/initialized dahil: gövdesiz 202
        guard let id, !(id is NSNull) else { return (202, nil) }

        guard let method = message["method"] as? String else {
            return (200, Self.encode(Self.rpcError(id: id, code: -32600, message: "'method' alanı eksik")))
        }
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            // İstemcinin sürümü tanıdıksa uzlaşma için kendi sürümümüzü öneririz
            var version = Self.defaultProtocolVersion
            if let clientVersion = params["protocolVersion"] as? String,
               Self.knownProtocolVersions.contains(clientVersion) {
                version = clientVersion
            }
            let result: [String: Any] = [
                "protocolVersion": version,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "BRAMPP", "version": Self.appVersion]
            ]
            return (200, Self.encode(Self.rpcResult(id: id, result: result)))

        case "ping":
            return (200, Self.encode(Self.rpcResult(id: id, result: [String: Any]())))

        case "tools/list":
            // İzin verilmeyen araçlar hiç GÖRÜNMEZ — yapay zekâ istemcisi yasak bir işlemi
            // denemeye kalkışmasın. (Yine de denerse tools/call ayrıca reddeder.)
            return (200, Self.encode(Self.rpcResult(id: id, result: ["tools": Self.permittedToolDefinitions()])))

        case "tools/call":
            guard let toolName = params["name"] as? String, !toolName.isEmpty else {
                return (200, Self.encode(Self.rpcError(id: id, code: -32602, message: "'name' alanı eksik")))
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            switch await callTool(name: toolName, arguments: arguments) {
            case .invalidParams(let message):
                return (200, Self.encode(Self.rpcError(id: id, code: -32602, message: message)))
            case .text(let text):
                return (200, Self.encode(Self.rpcResult(id: id, result: Self.toolContent(text, isError: false))))
            case .failure(let text):
                return (200, Self.encode(Self.rpcResult(id: id, result: Self.toolContent(text, isError: true))))
            }

        default:
            return (200, Self.encode(Self.rpcError(id: id, code: -32601, message: "Bilinmeyen metot: \(method)")))
        }
    }

    private static func rpcResult(id: Any, result: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func rpcError(id: Any, code: Int, message: String) -> [String: Any] {
        let payload: [String: Any] = ["code": code, "message": message]
        return ["jsonrpc": "2.0", "id": id, "error": payload]
    }

    private static func toolContent(_ text: String, isError: Bool) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }

    // MARK: - Araç Tanımları

    /// JSON Schema özelliği — `enum` verilirse izin verilen değerler kısıtlanır.
    private static func property(_ type: String, _ description: String,
                                 allowed: [String]? = nil) -> [String: Any] {
        var property: [String: Any] = ["type": type, "description": description]
        if let allowed { property["enum"] = allowed }
        return property
    }

    /// JSON Schema nesnesi (inputSchema) — argümansız araçlarda `properties` boştur.
    private static func schema(_ properties: [String: Any] = [:],
                               required: [String] = []) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        return schema
    }

    /// Uygulama süreci yönetilen platformlar — PHP ve static'te başlatılacak bir süreç yoktur.
    private static let appPlatforms: Set<Platform> = [.nodejs, .python, .dotnet]

    /// Motor seçimi yapılan veritabanı araçlarında kabul edilen değerler.
    private static let dbEngines = ["mysql", "postgres"]

    private static let http2Note = "Bir Apache sitesinde ilk açılışında Apache event kipine geçer ve bir kez yeniden başlar (açık bağlantılar kopar)."

    private static func toolSpecs() -> [ToolSpec] {
        let nameOnly: [String: Any] = ["name": property("string", "Alan adı")]

        let createProperties: [String: Any] = [
            "name": property("string", "Alan adı, ör. myapp.test"),
            "platform": property("string", "Varsayılan: php",
                                 allowed: ["php", "nodejs", "python", "dotnet", "static"]),
            "web_server": property("string", "Varsayılan: apache", allowed: ["apache", "nginx"]),
            "port": property("integer", "Backend portu (nodejs/python/dotnet). Belirtilmezse boş bir port atanır."),
            "ssl": property("boolean", "HTTPS sertifikası üret — varsayılan: true"),
            "http2": property("boolean", "HTTP/2'yi aç — varsayılan: false. " + http2Note)
        ]
        let updateProperties: [String: Any] = [
            "name": property("string", "Güncellenecek alan adı"),
            "php_version": property("string", "Yalnızca PHP domainlerinde. Siteye özel PHP sınırı varsa değişiklik iki sürümde de süren istekleri keser.",
                                    allowed: PHPVersion.allCases.map(\.rawValue)),
            "port": property("integer", "Backend portu — yalnızca nodejs/python/dotnet domainlerinde"),
            "ssl": property("boolean", "HTTPS aç/kapat. Kapatılırsa HTTP→HTTPS yönlendirmesi de kapanır."),
            "web_server": property("string", "Web sunucusunu değiştirir — eski sunucunun vhost'u kaldırılır. HTTP/2 açık siteyi Apache'ye taşımak da Apache'yi bir kez yeniden başlatabilir.",
                                   allowed: ["apache", "nginx"]),
            "document_root": property("string", "Site klasörünün mutlak yolu, ör. /Users/ben/Projeler/site"),
            "redirect_to_https": property("boolean", "HTTP isteklerini HTTPS'e yönlendir"),
            "http2": property("boolean", "HTTP/2'yi aç/kapat; yalnızca SSL açık sitede. " + http2Note),
            "max_request_size": property("string", "En büyük istek, ör. 100M. PHP sitesinde en büyük dosya yüklemesidir. Boş metin: sınır yok (PHP'de php.ini'deki değer)."),
            "memory_limit": property("string", "Yalnızca PHP: bu sitenin bellek sınırı, ör. 512M; 0 sınırsız. Boş metin: php.ini'deki değer. PHP sınırlarını değiştirmek o PHP sürümünde süren istekleri keser."),
            "max_execution_time": property("integer", "Yalnızca PHP: bu sitenin çalışma süresi, saniye (0–3600; 0 sınırsız). -1: php.ini'deki değer."),
            "display_errors": property("string", "Yalnızca PHP: hatalar bu sitede ekranda gösterilsin mi. default: php.ini'deki gibi.",
                                       allowed: ["on", "off", "default"]),
            "browser_cache": property("boolean", "false: tarayıcı hiçbir şeyi saklamaz, CSS/JS değişikliği yenileyince görünür; önceden saklananlar için bir kez ⌘⇧R gerekir. Varsayılan: true"),
            "directory_listing": property("boolean", "false: index dosyası olmayan klasör listelenmez, 403 döner. Varsayılan: true. PHP ve statik siteler."),
            "service_dependencies": [
                "type": "array",
                "description": "Başlatılmadan önce çalışıyor olması gereken servis id'leri, ör. [\"mariadb\",\"redis\"]. Boş dizi: bağımlılık yok.",
                "items": ["type": "string"]
            ]
        ]
        let enabledProperties: [String: Any] = [
            "name": property("string", "Alan adı"),
            "enabled": property("boolean", "true: etkinleştir, false: devre dışı bırak")
        ]
        let domainLogProperties: [String: Any] = [
            "name": property("string", "Alan adı"),
            "kind": property("string", "Hangi log — varsayılan: error. 'app' yalnızca nodejs/python/dotnet domainlerinde vardır.",
                             allowed: ["error", "access", "app"]),
            "lines": property("integer", "Kaç satır — varsayılan 100, en çok 1000")
        ]
        let serviceProperties: [String: Any] = [
            "id": property("string", "Servis id'si, ör. mariadb")
        ]
        let logProperties: [String: Any] = [
            "lines": property("integer", "Kaç satır — varsayılan 50, en çok 500"),
            "level": property("string", "Düzeye göre süz — varsayılan all",
                              allowed: ["all", "error", "warning"]),
            "search": property("string", "Yalnızca bu metni içeren satırlar (büyük/küçük harf duyarsız)"),
            "since_minutes": property("integer", "Yalnızca son N dakika"),
            "source": property("string", "memory = canlı tampon (son ~300 satır), file = diskteki günlük geçmiş",
                               allowed: ["memory", "file"])
        ]
        let installProperties: [String: Any] = [
            "name": property("string", "Servis kimliği — service_status çıktısındaki id "
                             + "(ör. cloudflared, mailpit, redis, php@8.4)")
        ]
        let shareProperties: [String: Any] = [
            "name": property("string", "Alan adı, ör. myapp.test")
        ]
        let startShareProperties: [String: Any] = [
            "name": property("string", "Paylaşılacak alan adı — 'port' verilmezse zorunlu"),
            "username": property("string", "İsteğe bağlı: parolayla birlikte istenecek kullanıcı adı (1–64 ASCII karakter; boşluk, ':' ve '#' olmaz). Verilmezse '\(Localizer.shared.t("share.user"))'. Yalnızca 'password' ile birlikte verilir."),
            "password": property("string", "İsteğe bağlı: ziyaretçiden istenecek parola (4–64 ASCII karakter, boşluksuz). Verilmezse adresi bilen herkes girer. Port paylaşımında kullanılamaz. API'si kendi Authorization başlığını kullanan uygulamalar parolayla çalışmaz."),
            "port": property("integer", "Alan adı yerine YEREL BİR HTTP PORTU paylaş "
                             + "(ör. 5173 — npm run dev). Veritabanı/önbellek portları reddedilir."),
            "minutes": property("integer", "İsteğe bağlı: paylaşım bu kadar dakika sonra kendiliğinden kapanır (1–1440). Verilmezse durdurulana kadar açık kalır. Açık bir paylaşımda süreyi şu andan yeniden başlatır.")
        ]
        let dbListProperties: [String: Any] = [
            "engine": property("string", "Varsayılan: mysql", allowed: dbEngines)
        ]
        let dbCreateProperties: [String: Any] = [
            "name": property("string", "Veritabanı adı — yalnızca harf, rakam ve alt çizgi"),
            "engine": property("string", "Varsayılan: mysql", allowed: dbEngines)
        ]
        let dbExportProperties: [String: Any] = [
            "name": property("string", "Dökümü alınacak veritabanı adı"),
            "engine": property("string", "Varsayılan: mysql", allowed: dbEngines),
            "path": property("string", "Hedef .sql dosyasının MUTLAK yolu. Verilmezse ~/Library/Application Support/BRAMPP/backups altına zaman damgalı yazılır.")
        ]
        let dbImportProperties: [String: Any] = [
            "name": property("string", "Dökümün uygulanacağı hedef veritabanı adı"),
            "path": property("string", "Okunacak .sql dosyasının MUTLAK yolu"),
            "engine": property("string", "Varsayılan: mysql", allowed: dbEngines),
            "create_if_missing": property("boolean", "Hedef veritabanı yoksa oluştur — varsayılan: true")
        ]
        let dbTablesProperties: [String: Any] = [
            "database": property("string", "Tabloları listelenecek veritabanı — db_list ile adları öğrenin"),
            "engine": property("string", "Varsayılan: mysql", allowed: dbEngines),
            "max_rows": property("integer", "En çok kaç tablo — varsayılan 500")
        ]
        let dbDescribeProperties: [String: Any] = [
            "database": property("string", "Veritabanı adı"),
            "table": property("string", "Tablo adı — db_tables ile öğrenin"),
            "engine": property("string", "Varsayılan: mysql", allowed: dbEngines)
        ]
        let dbQueryProperties: [String: Any] = [
            "sql": property("string", "Çalıştırılacak tek SQL ifadesi"),
            "engine": property("string", "Varsayılan: mysql", allowed: dbEngines),
            "database": property("string", "Bağlanılacak veritabanı — verilmezse mysql'de veritabanı seçilmez, postgres'te 'postgres' kullanılır"),
            "allow_write": property("boolean", "INSERT / UPDATE / REPLACE / MERGE'e izin ver — varsayılan: false. Veritabanları alanında YAZMA izni gerekir."),
            "allow_destructive": property("boolean", "DELETE / DROP / TRUNCATE / ALTER / CREATE / GRANT gibi veri veya ŞEMA kaybettirebilecek ifadelere izin ver — varsayılan: false. allow_write ile BİRLİKTE gönderilmelidir."),
            "max_rows": property("integer", "En çok kaç satır döndürülsün — varsayılan 100, en çok 1000"),
            "timeout_seconds": property("integer", "Sorgu bu sürede bitmezse durdurulur — varsayılan: okuma 60, yazma 300; en çok 1800")
        ]

        return [
            // MARK: Alan adları
            ToolSpec("list_domains",
                     title: "Alan Adlarını Listele",
                     description: "BRAMPP'te kayıtlı tüm alan adlarını listeler: platform, web sunucusu, port, site klasörü, etkin/çalışıyor, SSL ve HTTP/2; varsayılandan farklı site ayarları da yazılır.",
                     schema: schema(), scope: .domains, needsWrite: false),
            ToolSpec("create_domain",
                     title: "Alan Adı Oluştur",
                     description: "Yeni bir alan adı oluşturur: site klasörü, vhost, SSL sertifikası ve /etc/hosts girişi (127.0.0.1 ve ::1). Hosts adımı kullanıcının ekranında yönetici parolası ister; izin verilmezse hiçbir şey oluşturulmaz.",
                     schema: schema(createProperties, required: ["name"]),
                     scope: .domains, needsWrite: true, idempotent: false),
            ToolSpec("update_domain",
                     title: "Alan Adını Güncelle",
                     description: "Var olan bir alan adının ayarlarını değiştirir (PHP sürümü, port, SSL, HTTP/2, web sunucusu, site klasörü, siteye özel PHP sınırları, tarayıcı önbelleği, klasör listeleme, servis bağımlılıkları). YALNIZCA verilen alanlar değişir; vhost yeniden üretilir.",
                     schema: schema(updateProperties, required: ["name"]),
                     // destructive: site klasörünü değiştirebilir ve web sunucusu
                     // değişiminde ESKİ vhost dosyasını kaldırır — geri alınamaz etki.
                     scope: .domains, needsWrite: true, destructive: true),
            ToolSpec("set_domain_enabled",
                     title: "Alan Adını Etkinleştir/Devre Dışı Bırak",
                     description: "Alan adını etkinleştirir veya devre dışı bırakır (kayıt ve dosyalar korunur; vhost + hosts girişi kaldırılır/yeniden üretilir).",
                     schema: schema(enabledProperties, required: ["name", "enabled"]),
                     scope: .domains, needsWrite: true, destructive: true),
            ToolSpec("health_check",
                     title: "Bağlantı Testi",
                     description: "Alan adına gerçek bir HTTP isteği atarak sitenin yanıt verip vermediğini doğrular (yalnızca 'servis çalışıyor' bilgisinden farklı, uçtan uca test).",
                     schema: schema(nameOnly, required: ["name"]),
                     scope: .domains, needsWrite: false),
            ToolSpec("start_app",
                     title: "Uygulamayı Başlat",
                     description: "Node.js / Python / .NET alan adının arka plan uygulamasını başlatır (bağımlılık kurulumu ve start.sh dahil). PHP ve static platformlarda geçerli değildir.",
                     schema: schema(nameOnly, required: ["name"]),
                     scope: .domains, needsWrite: true),
            ToolSpec("stop_app",
                     title: "Uygulamayı Durdur",
                     description: "Node.js / Python / .NET alan adının çalışan arka plan uygulamasını durdurur.",
                     schema: schema(nameOnly, required: ["name"]),
                     scope: .domains, needsWrite: true, destructive: true),
            ToolSpec("app_status",
                     title: "Uygulama Durumu",
                     description: "Node.js / Python / .NET uygulamasının çalışma bilgisini döndürür (çalışıyor mu, PID'ler, komut, CPU, bellek).",
                     schema: schema(nameOnly, required: ["name"]),
                     scope: .domains, needsWrite: false),

            // MARK: Servisler
            ToolSpec("service_status",
                     title: "Servis Durumları",
                     description: "Tüm servislerin durumunu döndürür (id, ad, durum, port, sürüm).",
                     schema: schema(), scope: .services, needsWrite: false),
            ToolSpec("start_service",
                     title: "Servisi Başlat",
                     description: "Bir brew servisini başlatır (ör. httpd, nginx, mariadb, php@8.5, redis). Apache ve Nginx'in ayarı önce denetlenir; bozuksa neden döner.",
                     schema: schema(serviceProperties, required: ["id"]),
                     scope: .services, needsWrite: true),
            ToolSpec("stop_service",
                     title: "Servisi Durdur",
                     description: "Bir brew servisini durdurur (ör. httpd, nginx, mariadb, php@8.5, redis).",
                     schema: schema(serviceProperties, required: ["id"]),
                     scope: .services, needsWrite: true, destructive: true),
            ToolSpec("install_service",
                     title: "Servis Kur",
                     description: "Kurulu olmayan bir servisi Homebrew ile kurar (brew install). "
                         + "Dakikalar sürebilir; ilerleme BRAMPP penceresinde görünür. Yalnızca "
                         + "KATALOGDAKİ servisler kurulabilir — rastgele formül adı kabul edilmez.",
                     schema: schema(installProperties, required: ["name"]),
                     scope: .services, needsWrite: true, readOnly: false, destructive: false),
            ToolSpec("restart_service",
                     title: "Servisi Yeniden Başlat",
                     description: "Bir brew servisini yeniden başlatır — yapılandırma değişikliğini uygulamak için (kısa bir kesinti oluşur). Apache ve Nginx'in ayarı önce denetlenir; bozuksa çalışan sunucuya dokunulmaz ve neden döner.",
                     schema: schema(serviceProperties, required: ["id"]),
                     scope: .services, needsWrite: true, destructive: true),

            // MARK: Veritabanları
            ToolSpec("db_list",
                     title: "Veritabanlarını Listele",
                     description: "MariaDB/MySQL veya PostgreSQL veritabanlarını listeler.",
                     schema: schema(dbListProperties), scope: .databases, needsWrite: false),
            ToolSpec("db_create",
                     title: "Veritabanı Oluştur",
                     description: "Yeni bir MariaDB/MySQL veya PostgreSQL veritabanı oluşturur (varsa dokunmaz).",
                     schema: schema(dbCreateProperties, required: ["name"]),
                     scope: .databases, needsWrite: true),
            ToolSpec("db_export",
                     title: "Veritabanını Dışa Aktar (dump)",
                     description: "Bir veritabanının .sql dökümünü alır. MariaDB/MySQL için `mysqldump --single-transaction --routines --triggers`, PostgreSQL için `pg_dump` kullanılır — biçim standarttır, başka araçlarla da geri yüklenebilir. 'path' verilmezse döküm ~/Library/Application Support/BRAMPP/backups altına zaman damgalı adla yazılır. Döküm başarısız olursa yarım dosya SİLİNİR.",
                     schema: schema(dbExportProperties, required: ["name"]),
                     scope: .databases, needsWrite: true),
            ToolSpec("db_import",
                     title: "Veritabanına İçe Aktar (restore)",
                     description: "Bir .sql dökümünü hedef veritabanına uygular. Hedef yoksa create_if_missing=true ile oluşturulur. DİKKAT: döküm DROP/CREATE TABLE içeriyorsa mevcut veriler değişir — önce db_export ile yedek alın. MariaDB/MySQL'de bir saatte bitmeyen aktarım durdurulur ve hedef yarım kalır; daha büyük dökümü terminalden uygulayın.",
                     schema: schema(dbImportProperties, required: ["name", "path"]),
                     scope: .databases, needsWrite: true, destructive: true),
            ToolSpec("db_tables",
                     title: "Tabloları Listele",
                     description: "Bir veritabanındaki tabloları satır sayısı, yaklaşık boyut ve depolama motoruyla birlikte listeler. Şemayı keşfetmenin ilk adımı — tablo adlarını TAHMİN ETMEYİN, buradan alın.",
                     schema: schema(dbTablesProperties, required: ["database"]),
                     scope: .databases, needsWrite: false),
            ToolSpec("db_describe",
                     title: "Tabloyu Tanımla",
                     description: "Bir tablonun sütunlarını sırayla döndürür: ad, tip, NULL kabul edip etmediği, anahtar, varsayılan değer ve ek nitelikler (auto_increment gibi). Sorgu yazmadan ÖNCE sütun adlarını buradan doğrulayın.",
                     schema: schema(dbDescribeProperties, required: ["database", "table"]),
                     scope: .databases, needsWrite: false),
            ToolSpec("db_query",
                     title: "SQL Sorgusu Çalıştır",
                     description: "Tek bir SQL ifadesi çalıştırır; ilk satır sütun adlarıdır, yazmalarda etkilenen satır sayısı döner. "
                         + "Varsayılan YALNIZCA okumadır (SELECT/SHOW/DESCRIBE/EXPLAIN/WITH) ve salt-okunur işlemde çalışır. "
                         + "INSERT/UPDATE/REPLACE için allow_write=true; DELETE/DROP/TRUNCATE/ALTER/CREATE için ayrıca "
                         + "allow_destructive=true gerekir. Çoklu ifade ve dosyaya ulaşan ifadeler (LOAD_FILE, INTO OUTFILE, "
                         + "LOAD DATA, COPY, pg_read_file, lo_import…) reddedilir. İki bayrak birlikte saklı yordam yazmaya da "
                         + "izin verir; yordam, sunucunun ulaşabildiği dosya ve programlara erişebilir.",
                     schema: schema(dbQueryProperties, required: ["sql"]),
                     scope: .databases, needsWrite: false,
                     readOnly: false, destructive: true, idempotent: false),

            // MARK: Loglar
            ToolSpec("read_log",
                     title: "BRAMPP Konsolunu Oku",
                     description: "BRAMPP konsolundaki son kayıtları döndürür (hata ayıklama için).",
                     schema: schema(logProperties), scope: .logs, needsWrite: false),
            ToolSpec("read_domain_log",
                     title: "Alan Adı Logunu Oku",
                     description: "Bir alan adının web sunucusu error/access logunu veya (nodejs/python/dotnet için) uygulama logunu okur.",
                     schema: schema(domainLogProperties, required: ["name"]),
                     scope: .logs, needsWrite: false),

            // MARK: Paylaşım (Cloudflare Quick Tunnel)
            ToolSpec("list_shares",
                     title: "Paylaşımları Listele",
                     description: "Şu anda açık olan Cloudflare tünellerini ve herkese açık adreslerini döndürür.",
                     schema: schema(), scope: .sharing, needsWrite: false),
            ToolSpec("start_share",
                     title: "Paylaşımı Başlat",
                     description: "Bir alan adı (veya 'port' ile yerel bir HTTP portu) için Cloudflare "
                         + "Quick Tunnel açar ve HERKESE AÇIK bir https://<rastgele>.trycloudflare.com "
                         + "adresi döndürür. UYARI: bu adresi bilen herkes siteye erişebilir; sitede "
                         + "kimlik doğrulaması yoksa verileri de görür. Kullanıcı açıkça istemeden "
                         + "ÇAĞIRMA. Adres geçicidir, paylaşım durunca ölür.",
                     schema: schema(startShareProperties),
                     scope: .sharing, needsWrite: true, readOnly: false, destructive: false),
            ToolSpec("stop_share",
                     title: "Paylaşımı Durdur",
                     description: "Alan adının Cloudflare tünelini kapatır; herkese açık adres anında ölür.",
                     schema: schema(shareProperties, required: ["name"]),
                     scope: .sharing, needsWrite: true, readOnly: false, destructive: true)
        ]
    }

    /// MCP protokolüne verilecek araç listesi — izin verilmeyenler SÜZÜLÜR.
    ///
    /// Ayarlar HER çağrıda taze okunur: kullanıcı Ayarlar'dan izin değiştirdiğinde
    /// sunucuyu yeniden başlatması gerekmesin.
    private static func permittedToolDefinitions() -> [[String: Any]] {
        let settings = AppSettings.load()
        return toolSpecs()
            .filter { $0.isPermitted(in: settings) }
            .map(\.json)
    }
    /// **İzin tablosu: araç adı → (alan, yazma gerektirir mi).**
    ///
    /// Bu tablo ürünün güvenlik sınırı: 127.0.0.1:8765'e bağlanan bir yapay zekâ
    /// istemcisiyle yıkıcı araçlar arasındaki TEK engel. 23 girdinin `scope`/`needsWrite`
    /// çifti elle yazılıyor ve hiçbir seviyede doğrulaması yoktu — bir bayrağı ters
    /// çevirmek, yıkıcı bir aracı salt-okunur bir alanda sessizce görünür kılardı.
    ///
    /// Testlere ve ileride `spec/mcp-tools.json` üretimine açık. `ToolSpec`in kendisi
    /// private kalır: dışarıya sızması gereken şey şema değil, KARAR.
    static func permissionTable() -> [(name: String, scope: MCPScope, needsWrite: Bool)] {
        toolSpecs().map { ($0.name, $0.scope, $0.needsWrite) }
    }

    /// İki katmanlı geçidin ADLA sorulabilen hâli — `tools/list` süzmesiyle
    /// `tools/call` denetimi aynı yanıtı vermek ZORUNDA, testi de bunu sabitler.
    static func isToolPermitted(_ name: String, in settings: AppSettings) -> Bool {
        guard let spec = toolSpecs().first(where: { $0.name == name }) else { return false }
        return spec.isPermitted(in: settings)
    }

    /// Kurulum sayfası ve Ayarlar için: tüm araçların adları.
    static func allToolNames() -> [String] { toolSpecs().map(\.name) }

    /// Şu anki izinlerle gerçekten çağrılabilen araçların adları (Ayarlar'daki sayaç için).
    static func permittedToolNames() -> [String] {
        let settings = AppSettings.load()
        return toolSpecs().filter { $0.isPermitted(in: settings) }.map(\.name)
    }

    // MARK: - Araç Yürütme

    /// Yazma yapan araçları SIRAYA sokan karşılıklı dışlama kilidi (FIFO).
    ///
    /// Araç gövdeleri `await` sırasında MainActor'ı bırakır; iki paralel `tools/call`
    /// birbirinin "kontrol et → yaz" adımlarının ARASINA girebilir. İki eşzamanlı
    /// `create_domain` böylece aynı boş portu bulup ikisine de atayabiliyordu (aynı
    /// yarış: alan adı çakışma denetimi, servis durumu, vhost yazımı).
    ///
    /// Okuma araçları bu kilide GİRMEZ — paralel çalışmaları sorun değildir.
    private actor WriteGate {
        private var busy = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func lock() async {
            guard busy else { busy = true; return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func unlock() {
            // Kilit doğrudan sıradakine DEVREDİLİR: `busy` false'a çekilseydi araya
            // yeni gelen bir çağrı sıradakinin önüne geçebilirdi.
            guard !waiting.isEmpty else { busy = false; return }
            waiting.removeFirst().resume()
        }
    }

    private static let writeGate = WriteGate()

    struct ArgumentMistake: Error, Equatable { let message: String }

    /// Argümanları şemadaki türe getirir. Bazı istemciler sayıyı ve doğru/yanlışı METİN olarak
    /// gönderir; `as? Int` bunu sessizce yok sayar ve varsayılan uygulanırdı — `"600"` süreyi
    /// uzatmaz, `create_if_missing: "false"` veritabanını yine de oluştururdu.
    static func typed(_ arguments: [String: Any], schema: [String: Any]) -> Result<[String: Any], ArgumentMistake> {
        let properties = schema["properties"] as? [String: [String: Any]] ?? [:]
        var out = arguments.filter { !($0.value is NSNull) }          // null = gönderilmemiş
        for (key, value) in out {
            let text = (value as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
            switch properties[key]?["type"] as? String {
            case "integer":
                guard let n = value as? Int ?? text.flatMap({ Int($0) }) else {
                    return .failure(.init(message: "'\(key)' tam sayı olmalı: \(value)"))
                }
                out[key] = n
            case "boolean":
                guard let b = value as? Bool ?? text.flatMap({ Bool($0) }) else {
                    return .failure(.init(message: "'\(key)' true ya da false olmalı: \(value)"))
                }
                out[key] = b
            case "string" where !(value is String):
                // Sayı olarak gelen parola yok sayılsaydı site parolasız açılırdı.
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else {
                    return .failure(.init(message: "'\(key)' metin olmalı: \(value)"))
                }
                // `stringValue` 8.3'ü "8.300000000000001" yazar, PHP sürümü reddedilirdi.
                out[key] = CFNumberIsFloatType(n) && !(n is NSDecimalNumber) ? "\(n.doubleValue)" : n.stringValue
            default:
                break
            }
        }
        return .success(out)
    }

    private func callTool(name: String, arguments raw: [String: Any]) async -> ToolOutcome {
        guard let spec = Self.toolSpecs().first(where: { $0.name == name }) else {
            return .invalidParams("Bilinmeyen araç: \(name)")
        }
        // Liste süzme TEK savunma DEĞİLDİR: istemci `tools/list`te görmediği bir aracı
        // yine de çağırabilir (adı sabit yazılmış olabilir, izin sonradan kısılmış
        // olabilir). Bu yüzden her çağrı burada tekrar denetlenir.
        if let denial = Self.permissionDenial(for: spec) { return .failure(denial) }
        let arguments: [String: Any]
        switch Self.typed(raw, schema: spec.inputSchema) {
        case .success(let a):       arguments = a
        case .failure(let mistake): return .invalidParams(mistake.message)
        }

        // db_query künyesi okuma düzeyindedir ama allow_write=true ile YAZAR → o da sıraya girer
        let writes = spec.needsWrite || (name == "db_query" && arguments["allow_write"] as? Bool == true)
        guard writes else { return await dispatchTool(name: name, arguments: arguments) }

        await Self.writeGate.lock()
        let outcome = await dispatchTool(name: name, arguments: arguments)
        await Self.writeGate.unlock()
        return outcome
    }

    /// Araç gövdesini çalıştırır. Kilit/izin denetimi ÇAĞIRANIN işidir (bkz. callTool).
    private func dispatchTool(name: String, arguments: [String: Any]) async -> ToolOutcome {
        switch name {
        case "list_domains":       return toolListDomains()
        case "create_domain":      return await toolCreateDomain(arguments)
        case "update_domain":      return await toolUpdateDomain(arguments)
        case "set_domain_enabled": return await toolSetDomainEnabled(arguments)
        case "health_check":       return await toolHealthCheck(arguments)
        case "start_app":          return await toolControlApp(arguments, start: true)
        case "stop_app":           return await toolControlApp(arguments, start: false)
        case "app_status":         return await toolAppStatus(arguments)
        case "service_status":     return toolServiceStatus()
        case "start_service":      return await toolControlService(arguments, action: .start)
        case "stop_service":       return await toolControlService(arguments, action: .stop)
        case "restart_service":    return await toolControlService(arguments, action: .restart)
        case "install_service":    return await toolInstallService(arguments)
        case "read_log":           return toolReadLog(arguments)
        case "read_domain_log":    return await toolReadDomainLog(arguments)
        case "list_shares":        return await toolListShares()
        case "start_share":        return await toolStartShare(arguments)
        case "stop_share":         return await toolStopShare(arguments)
        case "db_list":            return await toolDBList(arguments)
        case "db_create":          return await toolDBCreate(arguments)
        case "db_export":          return await toolDBExport(arguments)
        case "db_import":          return await toolDBImport(arguments)
        case "db_query":           return await toolDBQuery(arguments)
        case "db_tables":          return await toolDBTables(arguments)
        case "db_describe":        return await toolDBDescribe(arguments)
        default:                   return .invalidParams("Bilinmeyen araç: \(name)")
        }
    }

    // MARK: - İzin Denetimi

    /// İzin yoksa kullanıcıya gösterilecek Türkçe açıklama, izin varsa `nil`.
    ///
    /// - Parameter requiresWrite: Aracın künyesindeki düzeyi geçersiz kılar —
    ///   `db_query` normalde okumayla çalışır ama `allow_write=true` verildiğinde
    ///   YAZMA izni ister.
    private static func permissionDenial(for spec: ToolSpec, requiresWrite: Bool? = nil) -> String? {
        let level = spec.scope.permission(in: AppSettings.load())
        let needsWrite = requiresWrite ?? spec.needsWrite
        if needsWrite ? level.allowsWrite : level.allowsRead { return nil }
        let verb = needsWrite ? "yazma" : "okuma"
        return "'\(spec.name)' aracı \(spec.scope.displayName) alanında \(verb) izni gerektiriyor "
             + "(şu anki düzey: \(level.displayName)) — bu işlem için izin verilmemiş. "
             + "İzni değiştirmek için: BRAMPP → Ayarlar → MCP → Erişim İzinleri"
    }

    /// `db_query` gibi çalışma anında düzey yükselten araçlar için ek denetim.
    private static func writeDenial(forToolNamed name: String) -> String? {
        guard let spec = toolSpecs().first(where: { $0.name == name }) else { return nil }
        return permissionDenial(for: spec, requiresWrite: true)
    }

    private func toolListDomains() -> ToolOutcome {
        guard let manager = domainManager else { return .failure("DomainManager hazır değil") }
        let list: [[String: Any]] = manager.domains.map { domain in
            var entry: [String: Any] = [
                "name":       domain.name,
                "platform":   domain.platform.rawValue,
                "webServer":  domain.webServer.rawValue,
                "isEnabled":  domain.isEnabled,
                "isRunning":  domain.isRunning,
                "sslEnabled": domain.sslEnabled,
                "http2":      domain.sslEnabled && domain.http2Enabled,
                "documentRoot": domain.documentRoot,
                "url":        domain.url
            ]
            if let port = domain.port { entry["port"] = port } else { entry["port"] = NSNull() }
            if domain.platform == .php { entry["phpVersion"] = domain.phpVersion?.rawValue }
            if domain.sslEnabled, !domain.redirectHTTPToHTTPS { entry["redirectToHTTPS"] = false }
            entry["maxRequestSize"]     = domain.maxBodySize
            entry["memoryLimit"]        = domain.phpMemoryLimit
            entry["maxExecutionTime"]   = domain.phpMaxTime
            entry["displayErrors"]      = domain.phpShowErrors.map { $0 ? "on" : "off" }
            entry["serviceDependencies"] = domain.serviceDependencies
            if domain.noBrowserCache { entry["browserCache"] = false }
            if !domain.listsDirectories { entry["directoryListing"] = false }
            return entry
        }
        return .text(Self.jsonText(list))
    }

    /// `create_domain` başarısızlığının istemciye söylenecek GERÇEK sebebi.
    ///
    /// Eskiden her başarısızlık "yönetici izni verilmemiş olabilir" diye raporlanıyordu;
    /// ajan da kullanıcıya parolayı yeniden girmesini söylüyordu — sorun ayrılmış bir ad
    /// ya da bozuk bir vhost olsa bile. Yönetici izni YALNIZCA hosts adımına özgüdür.
    static func createDomainFailureMessage(_ failure: AddDomainFailure, name: String) -> String {
        let detail = "Ayrıntılar BRAMPP konsolunda (read_log)."
        switch failure {
        case .brewMissing:
            return "'\(name)' oluşturulamadı — Homebrew bulunamadı. \(detail)"
        case .invalidName:
            return "'\(name)' geçerli bir alan adı değil — yalnızca harf, rakam, nokta ve tire kullanın."
        case .reservedName:
            return "'\(name)' sistem tarafından ayrılmış bir addır (localhost, broadcasthost, IP adresleri…) — farklı bir ad seçin."
        case .duplicateName:
            return "'\(name)' adında bir alan adı zaten var ya da şu an oluşturuluyor."
        case .invalidDocumentRoot:
            return "'\(name)' oluşturulamadı — site klasörü yolu geçersiz. \(detail)"
        case .noFreePort:
            return "'\(name)' oluşturulamadı — bu platform için boş port kalmadı. \(detail)"
        case .hostsNotWritten:
            return "'\(name)' oluşturulmadı — /etc/hosts kaydı yapılamadı (BRAMPP'ın istediği yönetici izni verilmedi ya da dosya yazılamadı). Hiçbir dosya veya kayıt oluşturulmadı; kullanıcı izni verdikten sonra yeniden deneyin. \(detail)"
        case .siteFolder:
            return "'\(name)' oluşturulamadı — site klasörü oluşturulamadı; kayıt geri alındı. \(detail)"
        case .vhost:
            return "'\(name)' oluşturulamadı — web sunucusu yapılandırması (vhost) yazılamadı ya da doğrulanamadı; kayıt geri alındı (site klasörü yerinde bırakıldı). \(detail)"
        }
    }

    private func toolCreateDomain(_ arguments: [String: Any]) async -> ToolOutcome {
        guard let manager = domainManager else { return .failure("DomainManager hazır değil") }

        guard let rawName = arguments["name"] as? String,
              !rawName.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .invalidParams("'name' argümanı zorunludur")
        }
        // Host adları harf duyarsızdır — UI'daki createDomain ile aynı normalleştirme
        let name = rawName.trimmingCharacters(in: .whitespaces).lowercased()

        guard DomainManager.isValidDomainName(name) else {
            return .failure("'\(name)' geçerli bir alan adı değil — yalnızca harf, rakam, nokta ve tire kullanın")
        }
        guard !manager.domains.contains(where: { $0.name.lowercased() == name }) else {
            return .failure("'\(name)' adında bir alan adı zaten kayıtlı")
        }

        let platformRaw = (arguments["platform"] as? String)?.lowercased() ?? "php"
        guard let platform = Platform(rawValue: platformRaw) else {
            return .invalidParams("'platform' geçersiz: \(platformRaw) — php|nodejs|python|dotnet|static")
        }
        let serverRaw = (arguments["web_server"] as? String)?.lowercased() ?? "apache"
        guard let webServer = WebServer(rawValue: serverRaw) else {
            return .invalidParams("'web_server' geçersiz: \(serverRaw) — apache|nginx")
        }
        let ssl = arguments["ssl"] as? Bool ?? true

        // Backend platformlarda port: verilmediyse uygulamanın kendi platform aralığının
        // (PathConfig.Ports) tabanından başlayıp BOŞ port aranır — arayüzden eklenen
        // domainlerle aynı aralıkta kalınır. (Yine de çakışırsa addDomain yedek atar.)
        var resolvedPort: Int? = nil
        if [Platform.nodejs, .python, .dotnet].contains(platform) {
            if let requested = arguments["port"] as? Int {
                // Arayüzdeki AddDomainSheet ile aynı üç denetim: aralık, çakışma,
                // web sunucusu portları. Doğrulanmadan yazılan port ya uygulamayı
                // hiç bağlanamaz hale getirir ya da Apache/Nginx'in portunu çalar.
                guard (1...65_535).contains(requested) else {
                    return .failure("Geçersiz port: \(requested) — 1-65535 aralığında olmalı")
                }
                guard !manager.isPortInUse(requested) else {
                    return .failure("Port \(requested) başka bir alan adı tarafından kullanılıyor")
                }
                if let svc = serviceManager {
                    let reserved: Set<Int> = [svc.currentApacheHTTPPort(), svc.currentApacheHTTPSPort(),
                                              svc.currentNginxHTTPPort(), svc.currentNginxHTTPSPort()]
                    guard !reserved.contains(requested) else {
                        return .failure("Port \(requested) bir web sunucusu tarafından kullanılıyor")
                    }
                }
                resolvedPort = requested
            } else {
                let range: ClosedRange<Int> = platform == .nodejs ? PathConfig.Ports.nodeRange
                    : (platform == .python ? PathConfig.Ports.pythonRange : PathConfig.Ports.dotnetRange)
                var candidate = range.lowerBound
                var attempts = 0
                while manager.isPortInUse(candidate), attempts < 50 {
                    candidate += 1
                    attempts += 1
                }
                resolvedPort = candidate
            }
        }

        // Kurulu olmayan bir sürümle site hiç açılmazdı
        var domain: Domain
        switch platform {
        case .php:
            domain = .php(name: name, version: .preferred,
                          ssl: ssl, webServer: webServer)
        case .nodejs:
            domain = .nodejs(name: name, version: NodeVersion.v22.orInstalled,
                             port: resolvedPort ?? PathConfig.Ports.nodeRange.lowerBound,
                             ssl: ssl, webServer: webServer)
        case .python:
            domain = .python(name: name, version: PythonVersion.v312.orInstalled, framework: .fastapi,
                             port: resolvedPort ?? PathConfig.Ports.pythonRange.lowerBound,
                             ssl: ssl, webServer: webServer)
        case .dotnet:
            domain = .dotnet(name: name, version: DotNetVersion.v8.orInstalled,
                             port: resolvedPort ?? PathConfig.Ports.dotnetRange.lowerBound,
                             ssl: ssl, webServer: webServer)
        case .static_:
            domain = .staticSite(name: name, ssl: ssl, webServer: webServer)
        }
        domain.redirectHTTPToHTTPS = ssl
        let wantsHTTP2 = arguments["http2"] as? Bool == true
        guard ssl || !wantsHTTP2 else { return .failure("HTTP/2 yalnızca HTTPS'te çalışır (ssl: true)") }
        domain.http2Enabled = wantsHTTP2

        log(key: "log.mcp.domainCreating",
            args: [name, platform.displayName, webServer.displayName], type: .command)
        // MCP yolunda "atla ve devam et" yok: hosts girişi yazılamadıysa hiçbir şey
        // oluşturulmaz (kanca verilmez).
        if let failure = await manager.addDomainDetailed(domain) {
            return .failure(Self.createDomainFailureMessage(failure, name: name))
        }

        // SSL üretilemediyse addDomain HTTP'ye düşmüş olabilir — KAYDEDİLEN hali raporla
        let stored = manager.domains.first { $0.name.lowercased() == name } ?? domain
        var summary = "'\(stored.name)' oluşturuldu — \(stored.platform.displayName), "
            + "\(stored.webServer.displayName), SSL: \(stored.sslEnabled ? "açık" : "kapalı")"
        if wantsHTTP2 { summary += ", HTTP/2: \(stored.sslEnabled && stored.http2Enabled ? "açık" : "açılamadı")" }
        if let p = stored.port { summary += ", port \(p)" }
        summary += "\nURL: \(stored.url)"
        return .text(summary)
    }

    /// Argümanlardaki `name` ile kayıtlı domaini bulur (host adları harf duyarsızdır).
    private func resolveDomain(_ arguments: [String: Any]) -> Result<Domain, ToolOutcome> {
        guard let manager = domainManager else { return .failure(.failure("DomainManager hazır değil")) }
        guard let name = arguments["name"] as? String,
              !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .failure(.invalidParams("'name' argümanı zorunludur"))
        }
        let needle = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard let domain = manager.domains.first(where: { $0.name.lowercased() == needle }) else {
            return .failure(.failure("'\(name)' adında bir alan adı bulunamadı (list_domains ile listeleyin)"))
        }
        return .success(domain)
    }

    /// `update_domain`in site ayarları: Düzenle penceresiyle aynı sınırlar. Boş metin (süre için -1) ayarı kaldırır.
    /// - Returns: geçersiz bir değer varsa istemciye söylenecek neden.
    static func applySiteSettings(_ arguments: [String: Any], to domain: inout Domain, changes: inout [String]) -> String? {
        func text(_ key: String) -> String? { (arguments[key] as? String)?.trimmingCharacters(in: .whitespaces) }
        if domain.platform != .php, let key = ["memory_limit", "max_execution_time", "display_errors"].first(where: { arguments[$0] != nil }) {
            return "'\(key)' yalnızca PHP alan adlarında geçerli — '\(domain.name)' platformu: \(domain.platform.displayName)"
        }
        if let on = arguments["redirect_to_https"] as? Bool {
            guard domain.sslEnabled || !on else { return "Yönlendirme için SSL açık olmalı (ssl: true)" }
            domain.redirectHTTPToHTTPS = on
            changes.append("HTTPS yönlendirmesi \(on ? "açık" : "kapalı")")
        }
        if let on = arguments["http2"] as? Bool {
            guard domain.sslEnabled || !on else { return "HTTP/2 yalnızca HTTPS'te çalışır (ssl: true)" }
            guard on || !domain.grpcEnabled || domain.webServer != .nginx else { return "gRPC açık sitede HTTP/2 kapatılamaz" }
            domain.http2Enabled = on
            changes.append("HTTP/2 \(on ? "açık" : "kapalı")")
        }
        if let size = text("max_request_size") {
            guard domain.platform != .static_ else { return "'max_request_size' statik sitelerde geçerli değil" }
            guard size.isEmpty || Domain.bytes(size).map({ $0 > 0 || domain.platform != .php }) == true else {
                return "'max_request_size' geçersiz: \(size) — ör. 100M ya da 1G"
            }
            domain.maxBodySize = size.isEmpty ? nil : size
            changes.append("en büyük istek: \(size.isEmpty ? "varsayılan" : size)")
        }
        if let size = text("memory_limit") {
            guard size.isEmpty || Domain.bytes(size) != nil else { return "'memory_limit' geçersiz: \(size) — ör. 512M; 0 sınırsız" }
            domain.phpMemoryLimit = size.isEmpty ? nil : size
            changes.append("bellek: \(size.isEmpty ? "php.ini" : size)")
        }
        if let time = arguments["max_execution_time"] as? Int {
            guard (-1...3600).contains(time) else { return "'max_execution_time' 0–3600 arasında olmalı; -1 php.ini'deki değer" }
            domain.phpMaxTime = time < 0 ? nil : time
            changes.append("çalışma süresi: \(time < 0 ? "php.ini" : "\(time) sn")")
        }
        if let mode = text("display_errors")?.lowercased() {
            switch mode {
            case "on":      domain.phpShowErrors = true
            case "off":     domain.phpShowErrors = false
            case "default": domain.phpShowErrors = nil
            default:        return "'display_errors' geçersiz: \(mode) — on|off|default"
            }
            changes.append("hata gösterimi: \(mode)")
        }
        if let on = arguments["browser_cache"] as? Bool {
            domain.noBrowserCache = !on
            changes.append("tarayıcı önbelleği \(on ? "açık" : "kapalı")")
        }
        if let on = arguments["directory_listing"] as? Bool {
            guard !appPlatforms.contains(domain.platform) else { return "'directory_listing' yalnızca PHP ve statik sitelerde geçerli" }
            domain.listsDirectories = on
            changes.append("klasör listeleme \(on ? "açık" : "kapalı")")
        }
        return nil
    }

    private func toolUpdateDomain(_ arguments: [String: Any]) async -> ToolOutcome {
        guard let manager = domainManager else { return .failure("DomainManager hazır değil") }
        let existing: Domain
        switch resolveDomain(arguments) {
        case .failure(let outcome): return outcome
        case .success(let d):
            // Site o sırada kapatılıyor, açılıyor ya da adı değişiyor olabilir: önce o bitsin.
            guard let current = await manager.settled(d.id) else { return .failure("'\(d.name)' bu arada silindi") }
            existing = current
        }

        var domain = existing
        var changes: [String] = []

        if let raw = arguments["php_version"] as? String {
            guard existing.platform == .php else {
                return .failure("'php_version' yalnızca PHP alan adlarında geçerli — "
                                + "'\(existing.name)' platformu: \(existing.platform.displayName)")
            }
            guard let version = PHPVersion(rawValue: raw) else {
                return .invalidParams("'php_version' geçersiz: \(raw) — "
                                      + PHPVersion.allCases.map(\.rawValue).joined(separator: "|"))
            }
            guard version.isInstalled || serviceManager?.unavailable.contains(version.brewPackage) != true else {
                return .failure("PHP \(raw) kurulu değil ve kurulamaz: Homebrew bu paketi artık kurmuyor. Daha yeni bir sürüm seçin.")
            }
            domain.phpVersion = version
            changes.append("PHP \(version.rawValue)")
        }

        if let requested = arguments["port"] as? Int {
            guard Self.appPlatforms.contains(existing.platform) else {
                return .failure("'port' yalnızca Node.js/Python/.NET alan adlarında geçerli — "
                                + "'\(existing.name)' platformu: \(existing.platform.displayName)")
            }
            // create_domain'deki ÜÇ denetimin aynısı: aralık, başka domainle çakışma,
            // web sunucusu portlarını çalma. (Kendi portu çakışma sayılmaz → excluding.)
            guard (1...65_535).contains(requested) else {
                return .failure("Geçersiz port: \(requested) — 1-65535 aralığında olmalı")
            }
            guard !manager.isPortInUse(requested, excluding: existing.id) else {
                return .failure("Port \(requested) başka bir alan adı tarafından kullanılıyor")
            }
            if let svc = serviceManager {
                let reserved: Set<Int> = [svc.currentApacheHTTPPort(), svc.currentApacheHTTPSPort(),
                                          svc.currentNginxHTTPPort(), svc.currentNginxHTTPSPort()]
                guard !reserved.contains(requested) else {
                    return .failure("Port \(requested) bir web sunucusu tarafından kullanılıyor")
                }
            }
            domain.port = requested
            changes.append("port \(requested)")
        }

        if let ssl = arguments["ssl"] as? Bool {
            domain.sslEnabled = ssl
            // SSL kapatıldıysa HTTPS yönlendirmesi anlamsız (ve zararlı: site erişilemez
            // hale gelirdi) — arayüzdeki Düzenle sayfasıyla aynı kural.
            if !ssl { domain.redirectHTTPToHTTPS = false }
            changes.append("SSL \(ssl ? "açık" : "kapalı")")
        }

        if let raw = arguments["web_server"] as? String {
            guard let webServer = WebServer(rawValue: raw.lowercased()) else {
                return .invalidParams("'web_server' geçersiz: \(raw) — apache|nginx")
            }
            domain.webServer = webServer
            if webServer == .apache { domain.grpcEnabled = false }       // Apache gRPC iletemez
            if webServer != existing.webServer { changes.append(webServer.displayName) }
        }

        if let problem = Self.applySiteSettings(arguments, to: &domain, changes: &changes) { return .failure(problem) }

        if let raw = arguments["document_root"] as? String {
            let path = raw.trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else {
                return .invalidParams("'document_root' boş olamaz — site klasörünün mutlak yolunu verin")
            }
            // updateDomain aynı denetimi tekrar yapar ama orada başarısızlık yalnızca
            // konsola loglanır; burada reddedip çağırana AÇIK hata döndürüyoruz.
            guard DomainManager.isValidDocumentRoot(path) else {
                return .failure("Geçersiz site klasörü: '\(path)' — '/' ile başlamalı; "
                                + "tırnak, $, \\, ;, { } ve satır sonu içeremez")
            }
            domain.customDocumentRoot = path
            changes.append("klasör \(path)")
        }

        if let raw = arguments["service_dependencies"] {
            guard let ids = raw as? [String] else {
                return .invalidParams("'service_dependencies' bir dizi olmalı, ör. [\"mariadb\",\"redis\"]")
            }
            let cleaned = ids.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let svc = serviceManager {
                let known = Set(svc.services.map(\.id))
                let unknown = cleaned.filter { !known.contains($0) }
                guard unknown.isEmpty else {
                    return .failure("Bilinmeyen servis id'si: \(unknown.joined(separator: ", ")) "
                                    + "(service_status ile listeleyin)")
                }
            }
            domain.serviceDependencies = cleaned.isEmpty ? nil : cleaned
            changes.append("bağımlılıklar: \(cleaned.isEmpty ? "yok" : cleaned.joined(separator: ", "))")
        }

        guard !changes.isEmpty else {
            return .invalidParams("Değiştirilecek alan verilmedi — alanlar için araç şemasına bakın")
        }

        // Web sunucusu DEĞİŞTİYSE eski sunucunun config dosyası geride kalır ve alan adını
        // servis etmeye devam ederdi (iki sunucu aynı adı sunar). updateDomain yalnızca YENİ
        // sunucunun config'ini yazdığından eskisi burada, YAZIMDAN ÖNCE kaldırılır —
        // setDomainEnabled(false) ile aynı davranış. Silmenin YAZIMDAN SONRAYA alınamamasının
        // nedeni: Apache→Nginx yönünde Nginx'in "companion" vhost'u tam da bu yola yazılır;
        // sonradan silmek taze companion'ı yok ederdi.
        var serverSwitchNote = ""
        if domain.webServer != existing.webServer {
            // Silme, updateDomain'in geri-alma korumasının DIŞINDA kalır: doğrulama
            // başarısız olup model ESKİ sunucuya döndürüldüğünde bu dosya geri yazılmaz
            // ve site 404 olurdu. İçeriği bellekte tutup geri dönüşü izliyoruz.
            let oldVHostPath = existing.vhostConfigPath
            let oldVHostContent = FileHelper.readString(oldVHostPath)
            FileHelper.remove(oldVHostPath)
            if let oldVHostContent {
                watchForServerSwitchRollback(domainID: existing.id,
                                             previousServer: existing.webServer,
                                             vhostPath: oldVHostPath,
                                             vhostContent: oldVHostContent)
            }
            serverSwitchNote = "\nNot: eski \(existing.webServer.displayName) yapılandırması kaldırıldı — "
                + "değişikliğin tamamlanması için restart_service ile "
                + "'\(existing.webServer.brewServiceID)' servisini yeniden başlatın."
        }

        log(key: "log.mcp.domainUpdating",
            args: [existing.name, changes.joined(separator: ", ")], type: .command)
        manager.updateDomain(domain, since: existing)

        // updateDomain vhost doğrulamasını ARKA PLANDA yapar ve gerekirse geri alır;
        // bu yüzden "kaydedildi" denir, "uygulandı" değil.
        return .text("'\(existing.name)' güncellendi — \(changes.joined(separator: ", "))"
                     + "\nYapılandırma doğrulaması arka planda tamamlanır; sonucu read_log ile görebilirsiniz."
                     + serverSwitchNote)
    }

    /// Web sunucusu değişiminde silinen ESKİ vhost'un geri-alma sigortası.
    ///
    /// `DomainManager.updateDomain` doğrulamayı ARKA PLANDA yapar; başarısız olursa modeli
    /// `previous`a (yani eski web sunucusuna) döndürür — ama bizim sildiğimiz eski vhost
    /// dosyasından haberi YOKTUR. Model eski sunucuya dönerse dosyayı biz geri yazarız,
    /// aksi halde geri alınmış bir güncellemeden sonra site config'siz (404) kalırdı.
    ///
    /// Dosya bu arada YENİDEN OLUŞMUŞSA dokunulmaz: kullanıcı elle geri almış ya da
    /// Nginx domaini için Apache "companion" vhost'u aynı yola yazılmış olabilir —
    /// bayat içerik taze config'i ezmemelidir.
    private func watchForServerSwitchRollback(domainID: UUID,
                                              previousServer: WebServer,
                                              vhostPath: String,
                                              vhostContent: String) {
        Task { @MainActor [weak self] in
            let deadline = Date().addingTimeInterval(Self.rollbackWatchSeconds)
            while Date() < deadline {
                try? await Task.sleep(for: .milliseconds(500))
                guard let manager = self?.domainManager,
                      let current = manager.domains.first(where: { $0.id == domainID })
                else { return }   // domain silinmiş veya uygulama kapanıyor
                guard current.webServer == previousServer else { continue }
                // Model eski sunucuya döndü → güncelleme geri alınmış
                if !FileHelper.exists(vhostPath) {
                    _ = FileHelper.write(vhostContent, to: vhostPath)
                    await manager.loadRestoredSites()       // dosya yokken yüklenmiş olabilir
                }
                return
            }
        }
    }

    private func toolHealthCheck(_ arguments: [String: Any]) async -> ToolOutcome {
        let domain: Domain
        switch resolveDomain(arguments) {
        case .failure(let outcome): return outcome
        case .success(let d):       domain = d
        }

        // DomainManager.healthCheck() sonucu arayüzde MODAL uyarı olarak gösterir ve geriye
        // değer DÖNDÜRMEZ. MCP istemcisine metin döndürebilmek — ve kullanıcının önüne
        // kapatması gereken bir pencere atmamak — için aynı istek burada tekrarlanır.
        let url = domain.url
        // -k: yerel mkcert sertifikası; -m 6: 6sn zaman aşımı; -L: yönlendirmeleri izle
        let result = await Shell.bashAsync(
            "curl -skL -o /dev/null -m 6 -w '%{http_code}' \(Shell.quote(url)) 2>/dev/null")
        let code = result.output.trimmingCharacters(in: .whitespacesAndNewlines)

        if let status = Int(code), (200..<400).contains(status) {
            return .text("✅ \(domain.name) yanıt veriyor — HTTP \(status)\n\(url)")
        }
        if code == "000" || code.isEmpty {
            return .failure("❌ \(domain.name) erişilemiyor — \(url)\n"
                            + "Kontrol edin: \(domain.webServer.displayName) çalışıyor mu "
                            + "(service_status), /etc/hosts kaydı var mı, SSL sertifikası mevcut mu?")
        }
        if ["502", "503", "504"].contains(code) {
            return .failure("⚠️ \(domain.name) HTTP \(code) — web sunucusu ayakta ama arkadaki "
                            + "uygulama yanıt vermiyor. start_app ile başlatmayı deneyin.")
        }
        return .failure("⚠️ \(domain.name) beklenmeyen durum kodu döndürdü: HTTP \(code)\n\(url)")
    }

    private func toolControlApp(_ arguments: [String: Any], start: Bool) async -> ToolOutcome {
        guard let manager = domainManager else { return .failure("DomainManager hazır değil") }
        let domain: Domain
        switch resolveDomain(arguments) {
        case .failure(let outcome): return outcome
        case .success(let d):       domain = d
        }
        guard Self.appPlatforms.contains(domain.platform) else {
            return .failure("'\(domain.name)' \(domain.platform.displayName) platformunda — "
                            + "başlatılıp durdurulacak bir uygulama süreci yok. "
                            + "PHP ve static siteler doğrudan web sunucusu tarafından servis edilir "
                            + "(start_service ile httpd/nginx).")
        }

        // İki AYRI anahtar: eylem sözcüğü cümlenin içinde çekimlendiğinden argüman
        // olarak geçirilemez (TR "başlatılıyor" ↔ EN "starting the … app").
        log(key: start ? "log.mcp.appStarting" : "log.mcp.appStopping",
            args: [domain.name], type: .command)
        switch (start, domain.platform) {
        case (true,  .python): await manager.startPythonApp(domain: domain)
        case (true,  _):       await manager.startNativeApp(domain: domain)
        case (false, .python): await manager.stopPythonApp(domain: domain)
        case (false, _):       await manager.stopNativeApp(domain: domain)
        }

        // Manager başarısızlıkta yalnızca loglar/uyarı gösterir — GERÇEK durumu doğrula
        let running = await NativeProcessManager.isRunning(domain: domain)
        if running == start {
            return .text("'\(domain.name)' \(start ? "başlatıldı" : "durduruldu")"
                         + (start ? " — \(domain.url)" : ""))
        }
        return .failure("'\(domain.name)' \(start ? "başlatılamadı" : "durdurulamadı") — nedeni read_log'da, "
                        + "uygulamanın kendi çıktısı read_domain_log'da (kind: app)")
    }

    private func toolAppStatus(_ arguments: [String: Any]) async -> ToolOutcome {
        let domain: Domain
        switch resolveDomain(arguments) {
        case .failure(let outcome): return outcome
        case .success(let d):       domain = d
        }
        guard Self.appPlatforms.contains(domain.platform) else {
            return .failure("'\(domain.name)' \(domain.platform.displayName) platformunda — "
                            + "izlenecek bir uygulama süreci yok (yalnızca Node.js, Python ve .NET).")
        }

        let running = await NativeProcessManager.isRunning(domain: domain)
        let info    = await NativeProcessManager.processInfo(for: domain)
        var entry: [String: Any] = [
            "name":      domain.name,
            "platform":  domain.platform.rawValue,
            "isRunning": running,
            "url":       domain.url
        ]
        entry["port"]       = domain.port      ?? NSNull()
        entry["wrapperPID"] = info.wrapperPID  ?? NSNull()
        entry["appPID"]     = info.appPID      ?? NSNull()
        entry["command"]    = info.command     ?? NSNull()
        entry["cpuPercent"] = info.cpu         ?? NSNull()
        entry["memoryMB"]   = info.memoryMB    ?? NSNull()
        return .text(Self.jsonText(entry))
    }

    private func toolSetDomainEnabled(_ arguments: [String: Any]) async -> ToolOutcome {
        guard let manager = domainManager else { return .failure("DomainManager hazır değil") }
        guard let name = arguments["name"] as? String, !name.isEmpty else {
            return .invalidParams("'name' argümanı zorunludur")
        }
        guard let enabled = arguments["enabled"] as? Bool else {
            return .invalidParams("'enabled' argümanı zorunludur (true/false)")
        }
        guard let domain = manager.domains.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            return .failure("'\(name)' adında bir alan adı bulunamadı")
        }
        guard domain.isEnabled != enabled else {
            guard enabled else { return .text("'\(domain.name)' zaten devre dışı") }
            // Eksik hosts satırını tamamlamanın yolu da bu çağrıdır. Kapatıp açmak aynı satırı
            // yazardı ama vhost'u baştan üretir, uygulamayı ve açık paylaşımı durdururdu.
            let hostsOK = await manager.addToHosts(domain.name)
            return .text(Self.domainToggledMessage(name: domain.name, enabled: true, hostsOK: hostsOK, already: true))
        }

        let hostsOK = await manager.setDomainEnabled(domain, enabled: enabled)

        // setDomainEnabled vhost yazılamazsa değişikliği UYGULAMAZ — gerçek durumu doğrula
        let current = manager.domains.first { $0.id == domain.id }?.isEnabled ?? domain.isEnabled
        guard current == enabled else {
            return .failure("'\(domain.name)' \(enabled ? "etkinleştirilemedi" : "devre dışı bırakılamadı") — ayrıntılar BRAMPP konsolunda (read_log)")
        }
        return .text(Self.domainToggledMessage(name: domain.name, enabled: enabled, hostsOK: hostsOK))
    }

    /// `set_domain_enabled` başarı metni. Hosts satırı yazılamadıysa bunu SÖYLER: istemci
    /// "etkinleştirildi" yanıtını "site açılıyor" diye okur, oysa ad hiç çözülmez.
    static func domainToggledMessage(name: String, enabled: Bool, hostsOK: Bool, already: Bool = false) -> String {
        let done = "'\(name)' " + (already ? "zaten etkin" : (enabled ? "etkinleştirildi" : "devre dışı bırakıldı"))
        guard !hostsOK else { return done }
        return enabled
            ? done + " — ANCAK /etc/hosts satırları eklenemedi (BRAMPP'ın istediği yönetici izni "
                   + "verilmedi ya da dosya yazılamadı); ad çözülmediği için site tarayıcıda açılmaz. "
                   + "Yeniden denemek için aynı çağrıyı tekrarlayın."
            : done + " — site artık sunulmuyor, ancak /etc/hosts satırları kaldırılamadı; ad hâlâ "
                   + "127.0.0.1'e çözülüyor."
    }

    private func toolServiceStatus() -> ToolOutcome {
        guard let manager = serviceManager else { return .failure("ServiceManager hazır değil") }
        let list: [[String: Any]] = manager.services.map { service in
            var entry: [String: Any] = [
                "id":     service.id,
                "name":   service.name,
                "status": service.status.rawValue
            ]
            if let port = service.port { entry["port"] = port } else { entry["port"] = NSNull() }
            if let version = service.version { entry["version"] = version } else { entry["version"] = NSNull() }
            return entry
        }
        return .text(Self.jsonText(list))
    }

    /// Servis üzerinde uygulanacak işlem — üç aracın ortak gövdesi için.
    private enum ServiceAction: String {
        case start, stop, restart

        var verb: String {
            switch self {
            case .start:   return "başlatma"
            case .stop:    return "durdurma"
            case .restart: return "yeniden başlatma"
            }
        }
    }

    private func toolControlService(_ arguments: [String: Any], action: ServiceAction) async -> ToolOutcome {
        guard let manager = serviceManager else { return .failure("ServiceManager hazır değil") }
        guard let id = arguments["id"] as? String, !id.isEmpty else {
            return .invalidParams("'id' argümanı zorunludur")
        }
        guard let service = manager.services.first(where: { $0.id == id }) else {
            return .failure("'\(id)' adında bir servis bulunamadı (service_status ile listeleyin)")
        }
        guard service.canToggle else {
            return .failure("'\(service.name)' başlatılıp durdurulamaz — yalnızca kurulu bir runtime")
        }

        // Web sunucusunun sonucu beklenir: ayarı bozuksa dokunulmamıştır ve nedeni söylenmelidir.
        if action != .stop, service.category == .webServer {
            // Süren durdurma beklenir: portu hâlâ açık görünür, başlatma "port kullanımda" diye geri dönerdi.
            for _ in 0..<300 where manager.services.first(where: { $0.id == id })?.isStopping == true { try? await Task.sleep(for: .milliseconds(100)) }
            if action == .start, await Shell.isProcessAlive(id) { return .text("'\(service.name)' zaten çalışıyor.") }
            if let refused = await manager.controlAndWait(service, action: action.rawValue) { return .failure(refused) }
            return manager.services.first { $0.id == id }?.status == .running
                ? .text("'\(service.name)' çalışıyor ve yanıt veriyor.")
                : .failure("'\(service.name)' yanıt vermiyor — ayrıntı için read_log.")
        }

        switch action {
        case .start:   manager.startService(service)
        case .stop:    manager.stopService(service)
        case .restart: manager.restartService(service)
        }
        return .text("'\(service.name)' için \(action.verb) komutu verildi — "
                     + "durum birkaç saniye içinde güncellenir (service_status ile doğrulayın).")
    }

    /// Bir konsol satırının süzgeçlerden geçip geçmediği.
    ///
    /// Saf fonksiyon: `read_log` süzgeçleri kabuk çağırmadan test edilebilsin diye
    /// ayrı tutuldu. `warning` düzeyi uyarı VE hataları kapsar — kullanıcı "sorunları
    /// göster" derken hatayı dışarıda bırakmak istemez.
    static func logLineMatches(level: String, search: String?,
                               entryLabel: String, text: String) -> Bool {
        switch level {
        case "error":   if entryLabel != "ERROR" { return false }
        case "warning": if entryLabel != "WARN" && entryLabel != "ERROR" { return false }
        default:        break
        }
        if let search, !search.isEmpty,
           text.range(of: search, options: .caseInsensitive) == nil { return false }
        return true
    }

    /// Diskteki `YYYY-MM-DD HH:mm:ss [DÜZEY] metin` satırını parçalar.
    static func parseFileLogLine(_ line: String) -> (date: String, label: String, text: String)? {
        // 19 karakter tarih + boşluk + "[ETİKET]" + boşluk
        guard line.count > 22,
              let open = line.firstIndex(of: "["),
              let close = line[open...].firstIndex(of: "]") else { return nil }
        let stamp = String(line[line.startIndex..<open]).trimmingCharacters(in: .whitespaces)
        guard stamp.count == 19 else { return nil }
        let label = String(line[line.index(after: open)..<close])
        let rest = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        return (stamp, label, rest)
    }

    private func toolReadLog(_ arguments: [String: Any]) -> ToolOutcome {
        let requested = arguments["lines"] as? Int ?? 50
        let count  = max(1, min(500, requested))
        let level  = (arguments["level"] as? String)?.lowercased() ?? "all"
        let search = arguments["search"] as? String
        let since  = (arguments["since_minutes"] as? Int).map { max(1, $0) }
        let source = (arguments["source"] as? String)?.lowercased() ?? "memory"

        guard ["all", "error", "warning"].contains(level) else {
            return .invalidParams("'level' geçersiz: \(level) — all|error|warning")
        }
        guard ["memory", "file"].contains(source) else {
            return .invalidParams("'source' geçersiz: \(source) — memory|file")
        }

        if source == "file" {
            // Diskteki geçmiş: bellekteki 300 satırlık tampon uzun işlemlerde
            // süpürüldüğü için "biraz önce ne oldu" ancak buradan yanıtlanır.
            // `since` verilmediyse pencere DARALTILMAZ: diskte tutulan tüm geçmiş
            // taranır. `?? 2` yüzünden "dört gün önce ne oldu" sorusu sessizce boş
            // dönüyordu — üstelik pencereyi GENİŞLETMENİN tek yolu, şemada DARALTICI
            // diye belgelenen `since_minutes`i vermekti.
            let days = since.map { max(1, Int(ceil(Double($0) / 1440.0)) + 1) }
                ?? ConsoleLogFile.retentionDays
            let raw = ConsoleLogFile.recentText(days: min(days, ConsoleLogFile.retentionDays))
            guard !raw.isEmpty else {
                return .text("Disk logu boş — Ayarlar'da 'Konsolu diske kaydet' kapalı olabilir.")
            }
            let cutoff = since.map { Date().addingTimeInterval(-Double($0) * 60) }
            let stampFmt = DateFormatter()
            stampFmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
            stampFmt.locale = Locale(identifier: "en_US_POSIX")

            var kept: [String] = []
            for line in raw.components(separatedBy: .newlines) where !line.isEmpty {
                guard let p = Self.parseFileLogLine(line) else { continue }
                if let cutoff, let d = stampFmt.date(from: p.date), d < cutoff { continue }
                guard Self.logLineMatches(level: level, search: search,
                                          entryLabel: p.label, text: p.text) else { continue }
                kept.append(line)
            }
            guard !kept.isEmpty else { return .text("Süzgeçlere uyan satır yok") }
            return .text(kept.suffix(count).joined(separator: "\n"))
        }

        guard let store = consoleStore else { return .failure("Konsol hazır değil") }
        let cutoff = since.map { Date().addingTimeInterval(-Double($0) * 60) }
        // Gösterim DAİMA `text` üzerinden: `message` ham/İngilizce yedektir ve
        // doğrudan kullanılırsa log satırları uygulamanın diline uymaz (dili dondurur).
        let matched = store.entries.filter { entry in
            if let cutoff, entry.timestamp < cutoff { return false }
            return Self.logLineMatches(level: level, search: search,
                                       entryLabel: entry.type.logLabel, text: entry.text)
        }
        guard !matched.isEmpty else {
            return .text(store.entries.isEmpty ? "Konsol boş" : "Süzgeçlere uyan satır yok")
        }
        return .text(matched.suffix(count)
            .map { "\($0.formattedTime) \($0.type.icon) \($0.text)" }
            .joined(separator: "\n"))
    }

    private func toolInstallService(_ arguments: [String: Any]) async -> ToolOutcome {
        guard let manager = serviceManager else { return .failure("ServiceManager hazır değil") }
        guard let name = (arguments["name"] as? String)?
            .trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            return .invalidParams("'name' zorunlu")
        }
        // Yalnızca KATALOGDAKİ servisler: rastgele formül adı kabul etmek, ajanın
        // makineye istediği paketi kurabilmesi demek olurdu.
        guard let svc = manager.services.first(where: { $0.id == name }) else {
            let ids = manager.services.map(\.id).filter { !manager.unavailable.contains($0) }.sorted().joined(separator: ", ")
            return .invalidParams("'\(name)' katalogda yok. Kurulabilir servisler: \(ids)")
        }
        guard svc.status == .notInstalled else {
            return .text("'\(svc.name)' zaten kurulu.")
        }
        guard !manager.unavailable.contains(svc.id) else {
            return .failure("'\(svc.name)' kurulamaz: Homebrew bu paketi artık kurmuyor. Daha yeni bir sürüm seçin.")
        }
        guard !manager.isInstalling else { return .failure("'\(svc.name)' kurulmadı: başka bir işlem sürüyor (\(manager.installationTitle)).") }
        if let problem = manager.installObstacle(svc) { return .failure(problem) }
        manager.installService(svc)
        return .text("'\(svc.name)' kurulumu başlatıldı — brew install \(svc.brewName ?? svc.id).\n\n"
                     + "Dakikalar sürebilir ve ilerleme BRAMPP penceresinde görünür. "
                     + "Bitip bitmediğini service_status ile kontrol edin.")
    }

    // MARK: - Paylaşım Araçları

    private func toolListShares() async -> ToolOutcome {
        guard let manager = tunnelManager else { return .failure("TunnelManager hazır değil") }
        // Bellekteki tablo, süreç dışarıdan öldüğünde kendiliğinden güncellenmez.
        // Sormadan önce gerçekle eşitle: bu araç ölü bir adresi ASLA açık paylaşım
        // diye bildirmemeli — karşı taraf Cloudflare'in 1033 hatasını görür.
        await manager.reconcile()
        // Ölü/başarısız kayıtlar listelenmez; adresi henüz gelmemiş olanlar öyle etiketlenir.
        let live = manager.tunnels.values
            .filter { $0.isLive || $0.state == .starting }
            .sorted { $0.domainName < $1.domainName }
        guard !live.isEmpty else { return .text("Açık paylaşım yok") }
        return .text(live.map { t in
            let url = t.publicURL ?? "(adres bekleniyor)"
            let status = t.publicURL == nil ? "" : t.isPublished ? "  yayında" : "  DNS'e yazılması bekleniyor, henüz açılmaz"
            let end = t.endsAt.map { "  kendiliğinden kapanacak: \(Localizer.shared.dayAndTime($0))" } ?? ""
            return "\(t.domainName) → \(url)\(status)\(end)  [yerel: \(t.origin)]"
        }.joined(separator: "\n"))
    }

    private static let dnsNote = "Adres, Cloudflare onu DNS'e yazınca açılır: genellikle saniyeler, yoğun saatlerde "
        + "dakikalar sürer. Durumu list_shares gösterir; yayımlanmadan adrese istek atmayın ve paylaşımı yeniden "
        + "başlatmayın, bekleme uzar.\n\n"

    /// `start_share`in argüman yanlışları. Yok sayılsalardı ("pass" gibi yanlış yazılmış bir ad da) site, isteyen
    /// parolalı ya da süreli sanırken herkese açılırdı.
    static func shareMistake(_ arguments: [String: Any]) -> String? {
        let known = ["name", "port", "username", "password", "minutes"]
        if let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) {
            return "Bilinmeyen argüman: '\(unknown)'. Kabul edilenler: \(known.joined(separator: ", "))"
        }
        if let minutes = arguments["minutes"] as? Int, !(1...1440).contains(minutes) { return "'minutes' 1–1440 arasında olmalı" }
        let user = arguments["username"] as? String, password = arguments["password"] as? String
        if arguments["port"] != nil {
            return user == nil && password == nil ? nil : "Port paylaşımında parola istenemez: önünde parolayı soracak bir web sunucusu yok. Alan adını paylaşın."
        }
        if let user {
            guard ShareRule.isValidUser(user) else { return "'username' 1–64 ASCII karakter olmalı; boşluk, ':' ve '#' içeremez" }
            guard password != nil else { return "'username' yalnızca 'password' ile birlikte verilir" }
        }
        return password.map(ShareRule.isValid) == false ? "'password' 4–64 ASCII karakter olmalı, boşluk içeremez" : nil
    }

    private func toolStartShare(_ arguments: [String: Any]) async -> ToolOutcome {
        guard let manager = tunnelManager else { return .failure("TunnelManager hazır değil") }
        if let mistake = Self.shareMistake(arguments) { return .invalidParams(mistake) }
        let minutes = arguments["minutes"] as? Int ?? 0
        func closing(_ key: String) -> String {
            manager.tunnel(for: key)?.endsAt.map { "Paylaşım kendiliğinden kapanacak: \(Localizer.shared.dayAndTime($0)). " } ?? ""
        }

        // Alan adı yerine düz bir yerel port paylaşımı — BRAMPP'ta kayıtlı olmayan
        // bir geliştirme sunucusu (npm run dev gibi) için.
        if let port = arguments["port"] as? Int {
            guard await manager.startPort(port, minutes: minutes) else {
                switch manager.lastPortRefusal {
                case .outOfRange:
                    return .invalidParams("'\(port)' geçerli bir port değil (1–65535).")
                case .reservedService(let name):
                    return .failure("Port \(port) paylaşılamaz — \(name) servisi. Veritabanı ve "
                                    + "önbellek servisleri internete açılmaz; Quick Tunnel zaten "
                                    + "yalnızca HTTP taşır.")
                case .notListening:
                    return .failure("Port \(port) dinlenmiyor — paylaşılan adres boş dönerdi. "
                                    + "Önce sunucuyu başlatın.")
                case .noAddress:
                    return .failure("Port \(port) paylaşılmadı: Cloudflare adres vermedi. Birkaç dakika sonra yeniden deneyin.")
                case nil:
                    return .failure("Port \(port) için tünel açılamadı — ayrıntı için read_log.")
                }
            }
            let key = TunnelManager.portKey(port)
            guard let url = manager.tunnel(for: key)?.publicURL else {
                return .failure("Tünel açıldı ama adres alınamadı.")
            }
            return .text("127.0.0.1:\(port) ARTIK HERKESE AÇIK: \(url)\n\n" + Self.dnsNote
                         + "Bu adresi bilen herkes erişebilir. \(closing(key))Kapatmak için: "
                         + "stop_share name=\"\(key)\"")
        }

        let domain: Domain
        switch resolveDomain(arguments) {
        case .failure(let outcome): return outcome
        case .success(let d):       domain = d
        }
        guard TunnelManager.isCloudflaredInstalled else {
            return .failure("cloudflared kurulu değil. Kurulum: brew install cloudflared")
        }
        // Önkoşul denetimi TEK yerde: TunnelManager.start(). Burada ikinci bir kopya
        // tutmak, MCP yolundan gelen reddin konsola iz bırakmamasına yol açıyordu —
        // oysa paylaşım güvenlikle ilgili ve her denemesi görünür olmalı.
        let password = arguments["password"] as? String, user = arguments["username"] as? String
        // Aynı adla ve parolayla yinelenen çağrı zararsızdır, açık adresi döndürür.
        if let password, let open = manager.tunnel(for: domain.name), open.isLive,
           open.rule?.password != password || user != nil && open.rule?.user != user {
            return .failure("'\(domain.name)' zaten paylaşılıyor. Kullanıcı adını ya da parolayı eklemek veya değiştirmek için önce stop_share ile kapatın.")
        }
        guard await manager.start(domain: domain, user: user, password: password, minutes: minutes) else {
            switch manager.lastBlock {
            case .domainDisabled:
                return .failure("'\(domain.name)' devre dışı — vhost'u yok, paylaşılamaz. "
                                + "Önce set_domain_enabled ile etkinleştirin.")
            case .webServerDown(let name):
                return .failure("'\(domain.name)' paylaşılamaz: \(name) çalışmıyor, siteyi "
                                + "sunacak bir sunucu yok. start_service ile başlatın.")
            case .appDown:
                return .failure("'\(domain.name)' paylaşılamaz: arka plan uygulaması çalışmıyor, "
                                + "ziyaretçi 502 görürdü. start_app ile başlatıp tekrar deneyin.")
            case .passwordFailed:
                return .failure("'\(domain.name)' paylaşılmadı: parola koruması devreye giremedi. Ayrıntı için read_log.")
            case .ownPassword(asksEveryone: true):
                return .failure("'\(domain.name)' paylaşılmadı: sitenin kendi parolası var, paylaşım parolası onun yerine geçemez. password vermeden paylaşın; ziyaretçiye sitenin kendi parolası sorulur.")
            case .ownPassword(asksEveryone: false):
                return .failure("'\(domain.name)' paylaşılmadı: sitenin kendi parola ayarı (çoğunlukla .htaccess'te) paylaşım parolasıyla çakışıyor; bu Mac'i muaf tutuyor ya da parola dosyası bu Mac'te yok. password vermeden PAYLAŞMAYIN: site herkese açık olabilir. Önce o ayarın kaldırılması gerekir.")
            case .folderInUse(let other):
                return .failure("'\(domain.name)' paylaşılmadı: '\(other)' aynı klasörü kullanıyor ve başka bir kullanıcı adı ya da parolayla paylaşılıyor. Aynı username ve password ile paylaşın ya da önce '\(other)' paylaşımını stop_share ile kapatın.")
            case .notLoaded(let name):
                return .failure("'\(domain.name)' paylaşılmadı: \(name) sitenin son ayarını yüklemedi, adres başka bir sayfayı gösterirdi. Birkaç saniye sonra yeniden deneyin; sürerse nedeni read_log'da.")
            case .noAddress:
                return .failure("'\(domain.name)' paylaşılmadı: Cloudflare adres vermedi. Art arda çok paylaşım açıldıysa birkaç dakika bekleyip yeniden deneyin.")
            case nil:
                return .failure("'\(domain.name)' için tünel açılamadı — ayrıntı için read_log.")
            }
        }
        guard let url = manager.tunnel(for: domain.name)?.publicURL else {
            return .failure("Tünel açıldı ama adres alınamadı.")
        }
        let rule = manager.tunnel(for: domain.name)?.rule
        return .text("'\(domain.name)' ARTIK HERKESE AÇIK: \(url)\n\n" + Self.dnsNote
                     + (rule.map { "Ziyaretçi kullanıcı adı '\($0.user)' ve paylaşım açılırken belirlenen parolayla girer. " }
                        ?? "Bu adresi bilen herkes siteye erişebilir. ") + closing(domain.name)
                     + "İşiniz bitince stop_share ile kapatın; uygulama kapanırken de otomatik kapanır.")
    }

    private func toolStopShare(_ arguments: [String: Any]) async -> ToolOutcome {
        guard let manager = tunnelManager else { return .failure("TunnelManager hazır değil") }
        guard let raw = (arguments["name"] as? String)?
            .trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return .invalidParams("'name' zorunlu")
        }
        // `start_share` ve `resolveDomain` adı küçüğe indiriyor, kayıt anahtarı da
        // öyle saklanıyor. Burada indirilmediği için "Foo.test" ile açılan bir
        // paylaşım "foo.test" ile kapatılamıyordu. Port anahtarı (":3000") harf
        // içermediğinden küçültmeden etkilenmez.
        let name = raw.lowercased()
        guard manager.tunnel(for: name) != nil else {
            return .failure("'\(raw)' için açık paylaşım yok")
        }
        // DÖNÜŞ DEĞERİ YUTULMAMALI. `false`, sürecin SIGTERM ve SIGKILL'i atlattığı
        // ve adresin HÂLÂ yayında olduğu anlamına gelir; kayıt da bilerek silinmez.
        // Koşulsuz "adres artık ölü" demek, ajanı üzerinden kullanıcıya kesin ve
        // yanlış bir güvence verir — site internete açık kalmaya devam eder.
        guard await manager.stop(domainName: name) else {
            return .failure("'\(name)' paylaşımı DURDURULAMADI — cloudflared süreci "
                          + "sinyalleri atlattı ve adres HÂLÂ yayında. Konsoldaki "
                          + "satır PID'i veriyor; süreci elle kapatmak gerekiyor.")
        }
        return .text("'\(name)' paylaşımı durduruldu — herkese açık adres artık ölü.")
    }

    private func toolReadDomainLog(_ arguments: [String: Any]) async -> ToolOutcome {
        guard let manager = domainManager else { return .failure("DomainManager hazır değil") }
        let domain: Domain
        switch resolveDomain(arguments) {
        case .failure(let outcome): return outcome
        case .success(let d):       domain = d
        }

        let requested = arguments["lines"] as? Int ?? 100
        let count = max(1, min(1000, requested))
        let kind  = (arguments["kind"] as? String)?.lowercased() ?? "error"

        let text: String
        switch kind {
        case "error":
            text = manager.readErrorLog(for: domain)
        case "access":
            text = manager.readAccessLog(for: domain)
        case "app":
            guard Self.appPlatforms.contains(domain.platform) else {
                return .failure("'app' logu yalnızca Node.js/Python/.NET alan adlarında bulunur — "
                                + "'\(domain.name)' platformu: \(domain.platform.displayName). "
                                + "kind: error veya access kullanın.")
            }
            text = await NativeProcessManager.readLogs(for: domain, lines: count)
        default:
            return .invalidParams("'kind' geçersiz: \(kind) — error|access|app")
        }

        let tail = Self.tail(text, lines: count)
        return .text(tail.isEmpty ? "Log boş" : tail)
    }

    // MARK: - Veritabanı Araçları

    /// Araç argümanındaki `engine` değerini çözer.
    private enum DBEngine: String {
        case mysql, postgres

        var displayName: String { self == .mysql ? "MariaDB/MySQL" : "PostgreSQL" }
    }

    private func resolveEngine(_ arguments: [String: Any]) -> Result<DBEngine, ToolOutcome> {
        let raw = (arguments["engine"] as? String)?.lowercased() ?? DBEngine.mysql.rawValue
        guard let engine = DBEngine(rawValue: raw) else {
            return .failure(.invalidParams("'engine' geçersiz: \(raw) — mysql|postgres"))
        }
        return .success(engine)
    }

    private struct PostgresServer {
        let id: String
        let port: Int
        /// Aracın tam yolu: sürümlü formül `bin`e bağlanmamış olabilir ve PATH'teki `psql` başka
        /// bir sürüme ait olabilir.
        func tool(_ name: String) -> String {
            let path = "\(Shell.brewPrefix)/opt/\(id)/bin/\(name)"
            return FileHelper.exists(path) ? Shell.quote(path) : name
        }
    }

    /// Çalışan PostgreSQL. Birden fazla sürüm kurulu olabilir — ÇALIŞAN ilki seçilir
    /// (arayüzdeki Veritabanı sekmesi de kullanıcının seçtiği sürümün portunu kullanır).
    private func runningPostgres() -> Result<PostgresServer, ToolOutcome> {
        guard let manager = serviceManager else {
            return .failure(.failure("ServiceManager hazır değil"))
        }
        guard let service = manager.services.first(where: {
            $0.id.hasPrefix("postgresql@") && $0.status == .running
        }) else {
            return .failure(.failure("Çalışan bir PostgreSQL bulunamadı — "
                                     + "service_status ile sürümü görüp start_service ile başlatın."))
        }
        return .success(PostgresServer(id: service.id, port: service.port ?? 5432))
    }

    /// `psql`/`createdb` çağrısı: önce `postgres` superuser'ı, olmazsa oturum kullanıcısı
    /// (ilk yapılandırma yapılmamış kurulumlarda postgres rolü henüz yoktur).
    /// `{U}` yer tutucusu kullanıcı bayrağıyla değiştirilir.
    ///
    /// İlk denemenin hata çıktısı YUTULUR: `2>&1 || ...` kalıbında ikinci deneme başarılı
    /// olsa bile ilkinin hata metni sonucun başına karışır ve sorgu çıktısını kirletirdi.
    private static func psqlFallback(_ command: String) -> String {
        command.replacingOccurrences(of: "{U}", with: "-U postgres") + " 2>/dev/null || "
            + command.replacingOccurrences(of: "{U}", with: "") + " 2>&1"
    }

    // MARK: SQL çalıştırma

    /// `MySQLClient.connect`, hatası ajana ne yapacağını söyleyen metne çevrilmiş olarak.
    private func resolveMySQL() async -> Result<MySQLClient, ToolOutcome> {
        switch await MySQLClient.connect() {
        case .success(let client): return .success(client)
        case .failure(.clientMissing):
            return .failure(.failure("MariaDB/MySQL istemcisi bulunamadı — install_service ile 'mariadb' kurun."))
        case .failure(let error):
            guard case .refused(let detail) = error else { return .failure(.failure("MariaDB/MySQL'e bağlanılamadı")) }
            let hint = error.isAccessDenied
                ? "root parolalı görünüyor: parolayı ~/.my.cnf dosyasına [client] bölümü altında 'password=…' olarak yazın."
                : "Sunucu çalışıyor mu? (service_status; başlatmak için start_service id=mariadb)"
            return .failure(.failure("MariaDB/MySQL'e bağlanılamadı — \(detail.isEmpty ? "yanıt yok" : detail)\n\(hint)"))
        }
    }

    /// Denetlenmiş tek bir ifadeyi çalıştırır ve yanıt metnini döner.
    private func runStatement(_ sql: String, access: SQLGate.Access, engine: DBEngine, database: String?,
                              rowLimit: Int, timeout: Int) async -> Result<String, ToolOutcome> {
        let result: Shell.Result
        // İstemciye sunucudan biraz fazla süre: önce sunucu durdursun ki sorgu arkada sürmesin.
        let clientTimeout = TimeInterval(timeout + 10), started = Date()
        switch engine {
        case .mysql:
            switch await resolveMySQL() {
            case .failure(let outcome): return .failure(outcome)
            case .success(let login):
                guard login.isParsable else {
                    return .failure(.failure("Hiçbir şey çalıştırılmadı: istemcinin çıktı biçimi değiştirilmiş. my.cnf "
                                             + "dosyalarının [mysql] bölümündeki silent, verbose ya da one-database satırını kaldırın."))
                }
                let script = SQLGate.mysqlScript(sql: sql, access: access, timeoutSeconds: timeout,
                                                 isMariaDB: login.isMariaDB)
                let r = await login.run(.data(Data(script.utf8)), database: database, timeout: clientTimeout,
                                        limit: access == .read ? SQLGate.readLimit(rows: rowLimit) : nil)
                if r.isSuccess {
                    return .success(SQLGate.renderMySQL(r.output, access: access, rowLimit: rowLimit, cut: r.isCut))
                }
                result = Shell.Result(output: "", error: SQLGate.mysqlError(r.error), exitCode: r.exitCode)
            }
        case .postgres:
            let server: PostgresServer
            switch runningPostgres() {
            case .failure(let outcome): return .failure(outcome)
            case .success(let s):       server = s
            }
            let r = await runPostgres(sql, access: access, server: server, database: database ?? "postgres",
                                      rowLimit: rowLimit, serverTimeout: timeout, timeout: clientTimeout)
            if r.isSuccess { return .success(SQLGate.renderPostgres(r.output, rowLimit: rowLimit, cut: r.isCut)) }
            result = r
        }

        var detail = result.error.isEmpty ? result.output : result.error
        // 1969: MariaDB max_statement_time · 3024: MySQL max_execution_time · 1317: MariaDB'nin
        // aynı sınırla durdurduğu ALTER (başkasının KILL QUERY'si de 1317 verir, süreye bakılır)
        let interrupted = detail.contains("ERROR 1317") && Date().timeIntervalSince(started) >= Double(timeout)
        if result.isTimeout {
            detail = "\(timeout) saniyede yanıt gelmedi ve bağlantı kapatıldı — sunucu işi arkada sürdürüyor olabilir. "
                   + "Yeniden göndermeden önce SHOW PROCESSLIST ile bakın."
        } else if interrupted || detail.contains("ERROR 1969") || detail.contains("ERROR 3024") || detail.contains("statement timeout") {
            detail = "Sorgu \(timeout) saniyede bitmedi ve durduruldu — sorguyu daraltın ya da timeout_seconds ile süreyi artırın."
        } else if detail.contains("ERROR 1792") || detail.contains("read-only transaction") {
            detail += "\nOkuma ifadeleri bayraklar ne olursa olsun salt-okunur işlemde çalışır. "
                    + (engine == .mysql
                       ? "Yazan bir işlevi DO işlev(…) ile çağırın (sayaç: ALTER SEQUENCE … RESTART); EXPLAIN UPDATE/DELETE "
                         + "yerine aynı WHERE ile EXPLAIN SELECT kullanın."
                       : "Sayaç için ALTER SEQUENCE … RESTART WITH n, yazan bir işlev için DO $$ BEGIN PERFORM işlev(…); END $$ kullanın.")
                    + " İkisi de allow_write ve allow_destructive ister."
        } else if detail.contains("ERROR 1295") {
            detail += "\nSunucu bu ifadeyi hazırlanmış ifade olarak kabul etmiyor — bir .sql dosyasına yazıp db_import ile uygulayın."
        }
        return .failure(.failure("Sorgu çalıştırılamadı (\(engine.displayName)):\n"
                                 + (detail.isEmpty ? "Sunucu yanıt vermedi (service_status)" : detail)))
    }

    /// SQL geçici dosyadan `psql -c`ye verilir: `-c` metni istemci komutu olarak YORUMLAMAZ
    /// (`\!` çalışmaz) ve dosyadan okunduğu için Türkçe harfler ayrışmaz.
    ///
    /// Okumada satırlar parça parça alınır (`FETCH_COUNT`) ve sınırda kesilir; yoksa psql LIMIT'siz
    /// bir sorgunun tamamını belleğe çeker.
    private func runPostgres(_ sql: String, access: SQLGate.Access, server: PostgresServer, database: String,
                             rowLimit: Int, serverTimeout: Int, timeout: TimeInterval) async -> Shell.Result {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("brampp-sql-\(UUID().uuidString)").path
        guard FileManager.default.createFile(atPath: file, contents: Data(sql.utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            return Shell.Result(output: "", error: "Geçici dosya yazılamadı", exitCode: -1)
        }
        defer { try? FileManager.default.removeItem(atPath: file) }
        // Dizge kuralı da sabitlenir: ayrıştırıcımız `\`nin kaçış OLMADIĞI kipi varsayıyor.
        let options = "-c standard_conforming_strings=on -c statement_timeout=\(serverTimeout * 1000)"
            + (access == .read ? " -c default_transaction_read_only=on" : "")
        var first: Shell.Result?
        // Önce `postgres` superuser'ı; ilk yapılandırma yapılmamış kurulumda o rol henüz yoktur.
        // İletiler aşağıda METİN olarak okunduğu için dil sabitlenir.
        for user in ["-U postgres", ""] {
            // `exec`: süre dolunca ya da sınırda kesilince sinyal kabuğa değil psql'e gitsin.
            let r = await Shell.runAsync("/bin/bash", arguments: ["-c",
                "export LC_ALL=en_US.UTF-8 PGCLIENTENCODING=UTF8 PGOPTIONS=\(Shell.quote(options)); "
                + "exec \(server.tool("psql")) -X -w -v ON_ERROR_STOP=1 -P pager=off -P null=NULL -A "
                + "-F \(Shell.quote(SQLGate.pgField)) -R \(Shell.quote(SQLGate.pgRecord)) "
                + (access == .read ? "-v FETCH_COUNT=500 " : "")
                + "-h 127.0.0.1 -p \(server.port) \(user) -d \(Shell.quote(database)) -c \"$(cat \(Shell.quote(file)))\""],
                timeout: timeout, trim: false,
                limit: access == .read ? SQLGate.readLimit(rows: rowLimit, separator: 0x1E) : nil)
            // Yalnızca BAĞLANIRKEN düşerse ikinci kullanıcı denenir. İfade giderken kopan bağlantı
            // ("connection to server was lost") farklıdır: sunucu işi bitirmiş olabilir, ikinci
            // deneme aynı satırı bir daha eklerdi.
            guard !r.isSuccess, r.error.hasPrefix("psql: error: connection to server at") else { return r }
            if first == nil { first = r }
        }
        return first ?? Shell.Result(output: "", error: "Bağlanılamadı", exitCode: -1)
    }

    private func toolDBList(_ arguments: [String: Any]) async -> ToolOutcome {
        let engine: DBEngine
        switch resolveEngine(arguments) {
        case .failure(let outcome): return outcome
        case .success(let e):       engine = e
        }

        switch engine {
        case .mysql:
            switch await runStatement("SHOW DATABASES", access: .read, engine: .mysql, database: nil,
                                      rowLimit: 10_000, timeout: 30) {
            case .failure(let outcome): return outcome
            case .success(let text):
                // İlk satır sütun adı, son satır "(N satır)" özeti
                return .text(text.components(separatedBy: "\n").dropFirst().dropLast().joined(separator: "\n"))
            }

        case .postgres:
            let server: PostgresServer
            switch runningPostgres() {
            case .failure(let outcome): return outcome
            case .success(let s):       server = s
            }
            let sql = "SELECT datname FROM pg_database WHERE datistemplate = false ORDER BY datname"
            let result = await Shell.brewBashAsync(Self.psqlFallback(
                "\(server.tool("psql")) -h 127.0.0.1 -p \(server.port) {U} -t -A -c \(Shell.quote(sql))"))
            let names = Self.nonEmptyLines(result.output)
            guard !names.isEmpty else {
                return .failure("PostgreSQL veritabanı listesi alınamadı — \(result.error.isEmpty ? result.output : result.error)")
            }
            return .text(names.joined(separator: "\n"))
        }
    }

    private func toolDBCreate(_ arguments: [String: Any]) async -> ToolOutcome {
        let engine: DBEngine
        switch resolveEngine(arguments) {
        case .failure(let outcome): return outcome
        case .success(let e):       engine = e
        }
        guard let name = arguments["name"] as? String, !name.isEmpty else {
            return .invalidParams("'name' argümanı zorunludur")
        }
        // Ad doğrudan SQL'e/komut satırına gömüldüğünden SINIRDA daraltılır (kaçış yerine reddetme)
        guard Self.isSafeIdentifier(name) else { return .failure(Self.invalidNameMessage(name)) }

        switch engine {
        case .mysql:
            if case .failure(let outcome) = await runStatement("CREATE DATABASE IF NOT EXISTS `\(name)`",
                                                               access: .destructive, engine: .mysql, database: nil,
                                                               rowLimit: 1, timeout: 30) {
                return outcome
            }

        case .postgres:
            let server: PostgresServer
            switch runningPostgres() {
            case .failure(let outcome): return outcome
            case .success(let s):       server = s
            }
            // createdb'de "IF NOT EXISTS" YOKTUR — MySQL'le aynı "varsa dokunma"
            // davranışını verebilmek için önce varlığı sorgulanır.
            let exists = await Shell.brewBashAsync(Self.psqlFallback(
                "\(server.tool("psql")) -h 127.0.0.1 -p \(server.port) {U} -t -A -c "
                + Shell.quote("SELECT 1 FROM pg_database WHERE datname='\(name)'")))
            if Self.nonEmptyLines(exists.output).contains("1") {
                return .text("'\(name)' PostgreSQL veritabanı zaten var — dokunulmadı")
            }
            // -- : ad tire ile başlasa bile seçenek olarak yorumlanmasın (uç-işaret)
            let result = await Shell.brewBashAsync(Self.psqlFallback(
                "\(server.tool("createdb")) -h 127.0.0.1 -p \(server.port) {U} -- \(Shell.quote(name))"))
            guard result.isSuccess else {
                return .failure("'\(name)' oluşturulamadı — \(result.error.isEmpty ? result.output : result.error)")
            }
        }

        log(key: "log.mcp.dbCreated", args: [name, engine.displayName], type: .success)
        return .text("'\(name)' veritabanı oluşturuldu — \(engine.displayName) (zaten varsa dokunulmadı)")
    }

    /// **Veritabanındaki tabloları listeler** — satır sayısı ve boyutla birlikte.
    ///
    /// `db_query` ile `SHOW TABLES` yazılabilirdi ama bu, bir yapay zekânın en sık
    /// ihtiyaç duyduğu işlemi ham SQL'e bırakmak demekti: motor başına farklı sorgu,
    /// farklı çıktı biçimi ve satır sayısını ayrıca sorma zorunluluğu.
    private func toolDBTables(_ arguments: [String: Any]) async -> ToolOutcome {
        let engine: DBEngine
        switch resolveEngine(arguments) {
        case .failure(let outcome): return outcome
        case .success(let e):       engine = e
        }
        guard let db = (arguments["database"] as? String)?
                .trimmingCharacters(in: .whitespaces), !db.isEmpty else {
            return .invalidParams("database gerekli — hangi veritabanının tabloları listelensin? "
                                  + "Adları db_list ile öğrenin.")
        }
        guard Self.isSafeIdentifier(db) else { return .failure(Self.invalidNameMessage(db)) }
        // Sorgu SABİT; kullanıcı metni yalnızca DOĞRULANMIŞ tanımlayıcı olarak girer.
        let sql: String
        switch engine {
        case .mysql:
            sql = "SELECT TABLE_NAME, TABLE_ROWS AS ROWS_ESTIMATE, ROUND(DATA_LENGTH/1024) AS DATA_KB, ENGINE "
                + "FROM information_schema.TABLES WHERE TABLE_SCHEMA = '\(db)' ORDER BY TABLE_NAME"
        case .postgres:
            sql = "SELECT c.relname AS table_name, c.reltuples::bigint AS rows_estimate, "
                + "pg_relation_size(c.oid) / 1024 AS data_kb FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace "
                + "WHERE n.nspname = 'public' AND c.relkind IN ('r','p') ORDER BY 1"
        }
        let limit = max(1, min(5000, arguments["max_rows"] as? Int ?? 500))
        switch await runStatement(sql, access: .read, engine: engine, database: db, rowLimit: limit, timeout: 60) {
        case .failure(let outcome): return outcome
        case .success(let text):    return .text(text == "0 satır" ? "'\(db)' içinde tablo yok." : text)
        }
    }

    /// **Bir tablonun sütunlarını, tiplerini ve anahtarlarını döndürür.**
    ///
    /// Salt-okunur. Tablo adı da tanımlayıcı olarak doğrulanır — sorgu sabittir.
    private func toolDBDescribe(_ arguments: [String: Any]) async -> ToolOutcome {
        let engine: DBEngine
        switch resolveEngine(arguments) {
        case .failure(let outcome): return outcome
        case .success(let e):       engine = e
        }
        guard let db = (arguments["database"] as? String)?
                .trimmingCharacters(in: .whitespaces), !db.isEmpty,
              let table = (arguments["table"] as? String)?
                .trimmingCharacters(in: .whitespaces), !table.isEmpty else {
            return .invalidParams("database ve table gerekli — tablo adlarını db_tables ile öğrenin.")
        }
        guard Self.isSafeIdentifier(db) else { return .failure(Self.invalidNameMessage(db)) }
        guard Self.isSafeIdentifier(table) else { return .failure(Self.invalidNameMessage(table)) }
        let sql: String
        switch engine {
        case .mysql:
            sql = "SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_KEY, COLUMN_DEFAULT, EXTRA "
                + "FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = '\(db)' "
                + "AND TABLE_NAME = '\(table)' ORDER BY ORDINAL_POSITION"
        case .postgres:
            sql = "SELECT column_name, data_type, is_nullable, '' AS column_key, column_default "
                + "FROM information_schema.columns WHERE table_schema = 'public' AND table_name = '\(table)' "
                + "ORDER BY ordinal_position"
        }
        switch await runStatement(sql, access: .read, engine: engine, database: db, rowLimit: 5000, timeout: 60) {
        case .failure(let outcome): return outcome
        // Olmayan tablo da "0 satır"dır; başarı gibi dönmek ajanı var olmayan bir tabloya yazdırırdı.
        case .success(let text) where text == "0 satır" || text.hasSuffix("(0 satır)"):
            return .failure("'\(db)' içinde '\(table)' adında bir tablo yok — adları db_tables ile öğrenin.")
        case .success(let text):
            return .text(text)
        }
    }

    private func toolDBQuery(_ arguments: [String: Any]) async -> ToolOutcome {
        let engine: DBEngine
        switch resolveEngine(arguments) {
        case .failure(let outcome): return outcome
        case .success(let e):       engine = e
        }
        guard let raw = arguments["sql"] as? String else {
            return .invalidParams("'sql' argümanı zorunludur")
        }
        let sql: String, access: SQLGate.Access, keyword: String
        switch SQLGate.inspect(raw, engine: engine == .mysql ? .mysql : .postgres) {
        case .rejected(let reason):          return .failure(reason)
        case let .accepted(text, level, kw): (sql, access, keyword) = (text, level, kw)
        }

        let allowWrite       = arguments["allow_write"] as? Bool ?? false
        let allowDestructive = arguments["allow_destructive"] as? Bool ?? false
        switch access {
        case .read:
            break
        case .write:
            // INSERT / UPDATE / REPLACE / MERGE — satır değiştirir, şema kaybettirmez.
            guard allowWrite else {
                return .failure("'\(keyword)' veri değiştirir — allow_write: true gönderin "
                                + "(veritabanları alanında YAZMA izni gerekir).")
            }
            if let denial = Self.writeDenial(forToolNamed: "db_query") { return .failure(denial) }
        case .destructive:
            // AYRI bir onay ister: bir satır güncellemek ile bir tabloyu düşürmek aynı istek
            // değildir ve aynı bayrağa bağlanamaz.
            guard allowWrite, allowDestructive else {
                return .failure("'\(keyword)' veri veya şema kaybettirebilir. "
                                + "Bunu gerçekten istiyorsanız allow_write: true İLE BİRLİKTE "
                                + "allow_destructive: true gönderin (veritabanları alanında "
                                + "YAZMA izni gerekir). Önce db_export ile yedek almanız önerilir.")
            }
            if let denial = Self.writeDenial(forToolNamed: "db_query") { return .failure(denial) }
        }

        var database: String?
        if let name = (arguments["database"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            guard Self.isSafeIdentifier(name) else { return .failure(Self.invalidNameMessage(name)) }
            database = name
        }
        let rowLimit = max(1, min(1000, arguments["max_rows"] as? Int ?? 100))
        let timeout  = max(1, min(1800, arguments["timeout_seconds"] as? Int ?? (access == .read ? 60 : 300)))

        switch await runStatement(sql, access: access, engine: engine, database: database,
                                  rowLimit: rowLimit, timeout: timeout) {
        case .failure(let outcome):
            return outcome
        case .success(let text):
            if access != .read { log(key: "log.mcp.dbQueryWrite", args: [engine.displayName], type: .warning) }
            return .text(text)
        }
    }

    // MARK: - Yardımcılar

    /// Metnin SON `lines` satırı — log dosyaları bütünüyle okunduğunda kırpmak için.
    private static func tail(_ text: String, lines: Int) -> String {
        let all = text.components(separatedBy: .newlines)
        // Dosya sonundaki boş satır "son satır" sayılmasın (aksi halde tail boş görünürdü)
        let trimmed = all.last?.isEmpty == true ? Array(all.dropLast()) : all
        return trimmed.suffix(lines).joined(separator: "\n")
    }

    /// Komut satırına/SQL'e gömülecek tanımlayıcı için sınır denetimi — kaçış yerine reddetme.
    /// Tire serbesttir (arayüz `my-shop` oluşturabiliyor) ama BAŞTA olamaz: seçenek sanılırdı.
    /// `\z`: `$` sondaki satır sonunu da kabul eder.
    static func isSafeIdentifier(_ name: String) -> Bool {
        name.range(of: "\\A[A-Za-z0-9_][A-Za-z0-9_-]*\\z", options: .regularExpression) != nil
    }

    private static func invalidNameMessage(_ name: String) -> String {
        "Geçersiz ad: '\(name)' — yalnızca harf, rakam, alt çizgi ve (başta olmamak üzere) tire kullanın"
    }

    /// MCP'den gelen .sql dosya yolunu doğrular.
    ///
    /// Yol kabuk komutuna gömüldüğünden sınırda KAÇIŞ yerine REDDETME uygulanır —
    /// DomainManager.isValidDocumentRoot ile aynı politika ve aynı yasak küme.
    /// Tek tırnak bilerek serbesttir: `Shell.quote` onu doğru kaçırır ve
    /// `/Users/me/O'Brien/yedek.sql` gibi meşru yollar reddedilmemelidir.
    /// Saf çekirdek — kabul edilebilirse `nil`, değilse ret gerekçesi döner.
    /// (Doğrudan test edilebilsin diye ToolOutcome'dan ayrıldı.)
    static func sqlPathRejection(_ raw: String) -> String? {
        let path = (raw as NSString).expandingTildeInPath
        if !path.hasPrefix("/") {
            return "'path' mutlak bir yol olmalı, ör. /Users/ad/yedekler/blog.sql"
        }
        if !path.lowercased().hasSuffix(".sql") {
            return "'path' .sql uzantılı olmalı"
        }
        let forbidden = CharacterSet(charactersIn: "\"$\\;{}\n\r\t`|&()<>")
        if path.rangeOfCharacter(from: forbidden) != nil {
            return "'path' kabuk metakarakteri içeremez"
        }
        return nil
    }

    private static func validatedSQLPath(_ raw: String) -> Result<String, ToolOutcome> {
        if let reason = sqlPathRejection(raw) { return .failure(.invalidParams(reason)) }
        return .success((raw as NSString).expandingTildeInPath)
    }

    /// Yedek dosya adı için zaman damgası — arayüzdeki Veritabanı sekmesiyle AYNI biçim.
    static func backupStamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmm"
        return f.string(from: Date())
    }

    /// Veritabanı dökümü alır (mysqldump / pg_dump).
    private func toolDBExport(_ arguments: [String: Any]) async -> ToolOutcome {
        let engine: DBEngine
        switch resolveEngine(arguments) {
        case .failure(let outcome): return outcome
        case .success(let e):       engine = e
        }
        guard let name = arguments["name"] as? String, !name.isEmpty else {
            return .invalidParams("'name' argümanı zorunludur")
        }
        guard Self.isSafeIdentifier(name) else { return .failure(Self.invalidNameMessage(name)) }

        let outPath: String
        if let raw = arguments["path"] as? String, !raw.isEmpty {
            switch Self.validatedSQLPath(raw) {
            case .failure(let outcome): return outcome
            case .success(let p):       outPath = p
            }
        } else {
            guard FileHelper.createDirectory(PathConfig.backups) else {
                return .failure("Yedek dizini oluşturulamadı: \(PathConfig.backups)")
            }
            outPath = "\(PathConfig.backups)/\(name)-\(Self.backupStamp()).sql"
        }
        // Var olan dosyanın ÜZERİNE yazma — mevcut bir yedeği sessizce yok etmek,
        // yedeğin var olma amacını ortadan kaldırır.
        guard !FileHelper.exists(outPath) else {
            return .failure("Dosya zaten var, üzerine yazılmadı: \(outPath)")
        }

        let result: Shell.Result
        switch engine {
        case .mysql:
            guard let dump = PathConfig.mysqlDump else {
                return .failure("Döküm aracı (mariadb-dump) bulunamadı — install_service ile 'mariadb' kurun.")
            }
            // --single-transaction: InnoDB'de tutarlı anlık görüntü (tabloları kilitlemez)
            // --routines --triggers: saklı yordamlar ve tetikleyiciler de dökülsün
            switch await resolveMySQL() {
            case .failure(let outcome): return outcome
            case .success(let access):
                result = await Shell.runAsync(dump, arguments: access.login
                    + ["--default-character-set=utf8mb4", "--single-transaction", "--routines", "--triggers",
                       "--result-file=\(outPath)", name])
            }
        case .postgres:
            let server: PostgresServer
            switch runningPostgres() {
            case .failure(let outcome): return outcome
            case .success(let s):       server = s
            }
            // -- : ad tire ile başlasa bile seçenek sanılmasın (uç-işaret)
            result = await Shell.brewBashAsync(Self.psqlFallback(
                "\(server.tool("pg_dump")) -h 127.0.0.1 -p \(server.port) {U} -f \(Shell.quote(outPath)) -- \(Shell.quote(name))"))
        }

        guard result.isSuccess else {
            // Yarım dosya bırakma: bozuk yedek, yedek yok demekten daha kötüdür
            // (kullanıcı yedeği olduğunu sanır). Arayüzdeki dumpDatabase ile aynı davranış.
            try? FileManager.default.removeItem(atPath: outPath)
            let err = result.error.isEmpty ? result.output : result.error
            return .failure("'\(name)' dökümü alınamadı — \(err.isEmpty ? "veritabanı çalışıyor mu?" : err)")
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: outPath))?[.size] as? Int ?? 0
        return .text("'\(name)' dökümü alındı — \(bytes / 1024) KB → \(outPath)")
    }

    /// .sql dökümünü hedef veritabanına uygular.
    private func toolDBImport(_ arguments: [String: Any]) async -> ToolOutcome {
        let engine: DBEngine
        switch resolveEngine(arguments) {
        case .failure(let outcome): return outcome
        case .success(let e):       engine = e
        }
        guard let name = arguments["name"] as? String, !name.isEmpty else {
            return .invalidParams("'name' argümanı zorunludur")
        }
        guard Self.isSafeIdentifier(name) else { return .failure(Self.invalidNameMessage(name)) }
        guard let rawPath = arguments["path"] as? String, !rawPath.isEmpty else {
            return .invalidParams("'path' argümanı zorunludur")
        }
        let inPath: String
        switch Self.validatedSQLPath(rawPath) {
        case .failure(let outcome): return outcome
        case .success(let p):       inPath = p
        }
        guard FileHelper.exists(inPath) else {
            return .failure("Dosya bulunamadı: \(inPath)")
        }

        let createIfMissing = arguments["create_if_missing"] as? Bool ?? true
        if createIfMissing {
            // Var olan veritabanına dokunmaz ("CREATE DATABASE IF NOT EXISTS" semantiği)
            switch await toolDBCreate(["name": name, "engine": engine.rawValue]) {
            case .text:                    break
            case .failure(let msg),
                 .invalidParams(let msg):  return .failure("Hedef veritabanı hazırlanamadı — \(msg)")
            }
        }

        let src = Shell.quote(inPath)
        let result: Shell.Result
        switch engine {
        case .mysql:
            // Kullanıcı ÖNCE yoklanır, döküm SONRA TEK KEZ uygulanır. `cmd1 || cmd2`
            // kalıbı burada güvenli değil: MySQL'de DDL örtük commit yapar, yani
            // yarıda kesilen ilk deneme geri ALINMAZ ve ikinci deneme o ana kadarki
            // INSERT'leri tekrar işleyip satırları ikiye katlar.
            //
            // Döküm de `--binary-mode` ile uygulanır: bir .sql dosyasındaki `\!` ya da
            // `system` satırı kullanıcının kabuğunda komut çalıştırabilirdi. `DELIMITER`
            // (yordam/tetikleyici dökümleri) bu kipte de çalışır.
            switch await resolveMySQL() {
            case .failure(let outcome): return outcome
            case .success(let login):
                let r = await login.run(.file(inPath), database: name, timeout: 3600)
                result = Shell.Result(output: "", error: r.isTimeout ? "Bir saatte bitmedi, durduruldu — hedef YARIM kalmış olabilir"
                                                                     : SQLGate.mysqlError(r.error, keepLine: true),
                                      exitCode: r.exitCode)
            }
        case .postgres:
            let server: PostgresServer
            switch runningPostgres() {
            case .failure(let outcome): return outcome
            case .success(let s):       server = s
            }
            // ON_ERROR_STOP=1 ŞART: onsuz psql, dökümdeki HER ifade hata verse bile 0 ile
            // biter ve araç tamamen başarısız bir geri yüklemeyi "aktarıldı" diye raporlar.
            // --single-transaction ise psqlFallback'in `||` yedeğini güvenli kılar: ilk
            // deneme yarıda kalırsa tamamen geri alınır, ikinci deneme yarım uygulanmış
            // bir veritabanının üstüne yazmaz. Arayüzdeki aynı iş de böyle yapılıyor.
            result = await Shell.brewBashAsync(Self.psqlFallback(
                "\(server.tool("psql")) -h 127.0.0.1 -p \(server.port) {U} -v ON_ERROR_STOP=1 --single-transaction "
                + "-d \(Shell.quote(name)) -f \(src)"))
        }

        guard result.isSuccess else {
            let err = result.error.isEmpty ? result.output : result.error
            return .failure("'\(name)' içine aktarım başarısız — \(err)")
        }
        return .text("'\(inPath)' → '\(name)' veritabanına aktarıldı")
    }

    private static func nonEmptyLines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func jsonText(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value,
                                                     options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    private static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object))
            ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Yanıt kodlanamadı"}}"#.utf8)
    }

    private static func textBody(_ text: String) -> Data { Data(text.utf8) }

    // MARK: - Köken Doğrulama

    /// Yalnızca gerçek loopback adları kabul edilir (TAM eşleşme, önek DEĞİL).
    private static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]

    /// `http://localhost:8765` gibi bir Origin'i ayrıştırıp host'u tam eşleştirir.
    static func isLoopbackOrigin(_ origin: String) -> Bool {
        guard let comps = URLComponents(string: origin),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host?.lowercased() else { return false }
        return loopbackHosts.contains(host)
    }

    /// `127.0.0.1:8765` biçimindeki Host başlığını doğrular (port isteğe bağlı).
    static func isLoopbackHost(_ header: String) -> Bool {
        let value = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard !value.isEmpty else { return false }
        // IPv6 köşeli parantezli biçim: [::1]:8765
        if value.hasPrefix("[") {
            guard let close = value.firstIndex(of: "]") else { return false }
            return loopbackHosts.contains(String(value[value.startIndex...close]))
        }
        let host = value.components(separatedBy: ":").first ?? value
        return loopbackHosts.contains(host)
    }

    // MARK: - HTTP Ayrıştırma / Yazma

    private static func parse(_ buffer: Data) -> HTTPParseResult {
        guard let separator = buffer.range(of: Data("\r\n\r\n".utf8)) else { return .incomplete }

        let headerData = buffer.subdata(in: buffer.startIndex..<separator.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else { return .invalid }

        var lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .invalid }
        lines.removeFirst()

        let parts = requestLine.split(separator: " ").map(String.init)
        guard parts.count >= 2 else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key   = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        // Content-Length SINIRDA doğrulanır: negatif değer (ör. "-1") aşağıdaki
        // Range'i lowerBound > upperBound yapar ve yakalanamaz bir trap üretir —
        // ayrıştırma MainActor'da koştuğundan tek satırlık bir istek uygulamayı
        // komple çökertirdi. 1 MB üstü bildirim de gövde birikmesini beklemeden reddedilir.
        let contentLength: Int
        if let raw = headers["content-length"] {
            guard let n = Int(raw), (0...maxRequestBytes).contains(n) else { return .invalid }
            contentLength = n
        } else {
            contentLength = 0
        }
        let bodyStart = separator.upperBound
        guard buffer.endIndex - bodyStart >= contentLength else { return .incomplete }
        let body = buffer.subdata(in: bodyStart..<(bodyStart + contentLength))

        // Sorgu dizesi yoldan ayrılır (?foo=bar)
        let path = parts[1].components(separatedBy: "?").first ?? parts[1]
        return .request(HTTPRequest(method: parts[0].uppercased(), path: path,
                                    headers: headers, body: body))
    }

    /// Yanıtı yazar ve bağlantıyı kapatır (her istek tek yanıtla biter — Connection: close).
    private static func send(_ status: Int, body: Data?,
                             contentType: String? = nil, on connection: NWConnection) {
        var head = "HTTP/1.1 \(status) \(reason(for: status))\r\n"
        head += "Content-Length: \(body?.count ?? 0)\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\n" }
        head += "Connection: close\r\n\r\n"

        var payload = Data(head.utf8)
        if let body { payload.append(body) }
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func reason(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 202: return "Accepted"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 501: return "Not Implemented"
        default:  return "Internal Server Error"
        }
    }
}
