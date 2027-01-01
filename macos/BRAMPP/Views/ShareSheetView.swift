import SwiftUI
import CoreImage.CIFilterBuiltins
import AppKit

/// Bir alan adını Cloudflare Quick Tunnel ile internete açma sayfası.
///
/// Sayfanın ilk ekranı KASITLI olarak bir onay ekranıdır: paylaşım düğmesine basmadan
/// önce kullanıcı neyin herkese açık olacağını okur. Geliştirme siteleri çoğu zaman
/// kimlik doğrulaması olmadan çalışır; "paylaş" düğmesinin bedeli görünür olmalı.
struct ShareSheetView: View {
    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var tunnelManager: TunnelManager
    @EnvironmentObject var serviceManager: ServiceManager
    @Environment(\.dismiss) private var dismiss

    let domain: Domain

    @State private var isWorking = false
    /// Önkoşul denetimi: sayfa açılır açılmaz koşar, düğme buna göre kilitlenir.
    @State private var block: TunnelManager.ShareBlock?
    @State private var isChecking = true
    @State private var user = Localizer.shared.t("share.user")
    /// `nil`: ad ve parola istenmez (varsayılan)
    @State private var password: String?
    /// Son seçilen süre hatırlanır: her seferinde süresiz gelseydi, unutulacak paylaşıma süre koymak da unutulurdu.
    @AppStorage("shareMinutes") private var minutes = 0

    private var tunnel: Tunnel? { tunnelManager.tunnel(for: domain.name) }
    private var isStarting: Bool { isWorking || tunnel?.state == .starting }

    /// Ad ya da parola değişince kalkabilecek engel. Kutular o yüzden görünür kalır.
    private var isLoginBlock: Bool {
        switch block {
        case .ownPassword(asksEveryone: true), .folderInUse: return true
        default: return false
        }
    }

    /// Yazılan ad ya da parola neden kullanılamaz
    private var loginProblem: String? {
        guard let password else { return nil }
        if !ShareRule.isValidUser(user) { return "dom.share.userInvalid" }
        return ShareRule.isValid(password) ? nil : "dom.share.passwordInvalid"
    }

    /// Engel nedeninin okunur karşılığı.
    private func blockText(_ b: TunnelManager.ShareBlock) -> String {
        switch b {
        case .domainDisabled:        return loc.t("dom.share.blockDisabled")
        case .webServerDown(let n):  return String(format: loc.t("dom.share.blockServer"), n)
        case .appDown:               return loc.t("dom.share.blockApp")
        case .passwordFailed:        return loc.t("dom.share.blockPassword")
        case .ownPassword(let all):  return loc.t(all ? "dom.share.blockOwnPassword" : "dom.share.blockExemptPassword")
        case .folderInUse(let n):    return String(format: loc.t("dom.share.blockFolder"), n)
        case .noAddress:             return loc.t("dom.share.blockAddress")
        case .notLoaded(let n):      return String(format: loc.t("dom.share.blockNotLoaded"), n)
        }
    }

    private func recheck() async {
        isChecking = true
        block = await TunnelManager.shareBlockReason(for: domain)
            ?? password.flatMap { tunnelManager.folderBlock(ShareRule(domain: domain, user: user, password: $0)) }
        isChecking = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ShareHeader(title: loc.t("dom.share.title"), subtitle: domain.name, tunnel: tunnel)

            if !TunnelManager.isCloudflaredInstalled {
                notInstalled
            } else if let t = tunnel, let url = t.publicURL {
                LiveShareView(tunnel: t, url: url, target: TunnelManager.displayOrigin(for: domain))
            } else if isStarting {
                starting
            } else {
                consent
            }
        }
        .padding(24)
        .frame(width: LiveShareView.sheetWidth)
        .interactiveDismissDisabled(isStarting)     // Esc ve ⌘. pencereyi kapatmasın, İptal'e gitsin: site arkada açılırdı
        .task { await recheck() }       // sayfa başına bir kez: onay ekranında dursaydı her dönüşte engelin nedenini silerdi
        .closesWhenShareEnds(tunnel, dismiss)
        .showsInstallation(of: serviceManager)
    }

    // MARK: - Durumlar

    private var consent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Çalışmayan siteyi paylaşmak ziyaretçiye boş bir adres verir; bu, bağlantıyı gönderdikten sonra fark
            // edilen sessiz bir hatadır.
            ShareNotice(title: block == nil ? nil : loc.t("dom.share.blocked"),
                        text: block.map(blockText) ?? loc.t(password == nil ? "dom.share.warn" : "dom.share.warnPassword"),
                        target: TunnelManager.displayOrigin(for: domain))

            if block == nil || isLoginBlock { options }

            Divider()

            HStack {
                Button(loc.t("common.cancel")) { dismiss() }
                if block != nil {
                    Button(loc.t("dom.share.recheck")) { Task { await recheck() } }
                        .disabled(isChecking)
                }
                Spacer()
                Button(loc.t("dom.share.start")) {
                    Task {
                        isWorking = true
                        let ok = await tunnelManager.start(domain: domain, user: user, password: password, minutes: minutes)
                        isWorking = false
                        // Başlatma yine de engellenirse (durum arada değişmiş olabilir)
                        // nedeni göster — sayfa sessizce kapanmasın.
                        if !ok {
                            await recheck()
                            block = block ?? tunnelManager.lastBlock
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(block != nil || isChecking || loginProblem != nil)
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(loc.t("dom.share.password"), isOn: Binding(
                get: { password != nil }, set: { password = $0 ? ShareRule.randomPassword() : nil }))
            if password != nil {
                HStack(spacing: 14) {
                    loginField("dom.share.user", $user)
                    loginField("dom.share.pass", Binding(get: { password ?? "" }, set: { password = $0 }))
                }
                Text(loc.t(loginProblem ?? "dom.share.passwordHint"))
                    .font(.caption).foregroundColor(loginProblem == nil ? .secondary : .red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            ShareLimitRow(minutes: $minutes)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .shareCard()
        .onChange(of: [user, password]) { if isLoginBlock { block = nil } }
    }

    private func loginField(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(loc.t(label)).font(.caption).foregroundColor(.secondary)
            TextField(loc.t(label), text: text)
                .labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
        }
    }

    private var starting: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 5) {
                    Text(loc.t("dom.share.starting")).fontWeight(.semibold)
                    // Bekleme boyunca ne olduğunu söyle: boş bir çubuk, tünelin kilitlendiği izlenimi veriyordu.
                    Text(loc.t("dom.share.startingHint")).font(.callout)
                    ShareTarget(address: TunnelManager.displayOrigin(for: domain))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .shareCard(.orange)
            Divider()
            HStack {
                Spacer()
                Button(loc.t("common.cancel")) {
                    Task { await tunnelManager.stop(domainName: domain.name); dismiss() }
                }
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private var notInstalled: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(loc.t("dom.share.needsCf"))
                Text("brew install cloudflared").font(.system(.callout, design: .monospaced))
                    .foregroundColor(.secondary).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .shareCard()
            Divider()
            HStack {
                Button(loc.t("common.cancel")) { dismiss() }
                Spacer()
                Button(loc.t(serviceManager.isInstalling ? "common.installing" : "dom.share.install")) {
                    Task { await serviceManager.installPackage(title: "cloudflared", command: "\(PathConfig.brew) install cloudflared") }
                }
                .disabled(serviceManager.isInstalling)
            }
        }
    }
}

extension View {
    /// Açık duran pencerede paylaşım biterse başlatma ekranı gelirdi: orada Return "Kapat" değil "Paylaşımı başlat"tır.
    func closesWhenShareEnds(_ tunnel: Tunnel?, _ dismiss: DismissAction) -> some View {
        onChange(of: tunnel?.publicURL) { old, new in if old != nil, new == nil { dismiss() } }
    }
}

/// Paylaşım kendiliğinden ne zaman kapansın?
struct ShareLimitRow: View {
    @EnvironmentObject var loc: Localizer
    @Binding var minutes: Int

    var body: some View {
        HStack {
            Text(loc.t("dom.share.limit"))
            Spacer()
            Picker(loc.t("dom.share.limit"), selection: $minutes) {
                ForEach(Tunnel.limits, id: \.self) { Text(loc.shareLimit($0)).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
    }
}

extension Localizer {
    /// "Süresiz", "4 saat"
    func shareLimit(_ minutes: Int) -> String {
        switch minutes {
        case 0:  return t("dom.share.limitNone")
        case 60: return t("dom.share.limitHour")
        default: return String(format: t("dom.share.limitHours"), minutes / 60)
        }
    }

    /// "bugün 15:41"
    func dayAndTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: code)
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }
}

/// Paylaşım pencerelerinin başlığı. Yayın durumunu rozetle gösterir, gövdeyi okumadan anlaşılsın.
struct ShareHeader: View {
    @EnvironmentObject var loc: Localizer
    let title: String
    var subtitle: String?
    let tunnel: Tunnel?

    var body: some View {
        let isLive = tunnel?.publicURL != nil
        let color: Color = tunnel?.isPublished == true ? .green : .orange
        HStack(spacing: 12) {
            Image(systemName: isLive ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(color)
                .frame(width: 40, height: 40)
                .background(color.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)      // VoiceOver simgeyi "Hücresel Veri" diye okuyor
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.bold())
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            // Adres DNS'e yazılana kadar "yayında" demek yanlıştır: o sırada hiçbir yerde açılmaz.
            if isLive {
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 7, height: 7)
                    Text(loc.t(tunnel?.isPublished == true ? "dom.share.badgeLive" : "dom.share.badgeWait")).font(.caption.bold())
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(color.opacity(0.14))
                .foregroundColor(color)
                .clipShape(Capsule())
            }
        }
    }
}

/// Paylaşmadan önceki uyarı ya da paylaşımı engelleyen neden
struct ShareNotice: View {
    var title: String?
    let text: String
    var target: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Label(title, systemImage: "exclamationmark.triangle.fill").font(.callout.bold()).foregroundColor(.orange)
            }
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let target { ShareTarget(address: target) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .shareCard(.orange)
    }
}

/// Paylaşılan yerel adres (`https://projem.test`)
struct ShareTarget: View {
    @EnvironmentObject var loc: Localizer
    let address: String

    var body: some View {
        HStack(spacing: 6) {
            Text(loc.t("dom.share.target"))
            Text(address).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        .font(.caption).foregroundColor(.secondary)
    }
}

extension View {
    /// Alan adı listesindeki kartlarla aynı biçim. `tint` verilirse o renkle boyanır.
    func shareCard(_ tint: Color? = nil) -> some View {
        let card = RoundedRectangle(cornerRadius: 10)
        return background(card.fill(tint?.opacity(0.10) ?? Color(NSColor.controlBackgroundColor)))
            .overlay(card.strokeBorder(tint?.opacity(0.30) ?? Color(NSColor.separatorColor)))
    }
}

/// Açık bir paylaşım: adres, karekod ve DNS durumu. Alan adı ve port paylaşımı ortak kullanır.
struct LiveShareView: View {
    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var tunnelManager: TunnelManager
    @Environment(\.dismiss) private var dismiss

    let tunnel: Tunnel
    let url: String
    /// Paylaşılan yerel adres (`https://projem.test`)
    let target: String

    /// Son basılan kopyala düğmesi. Metni tutulmaz: ad ile parola aynı olabilir.
    @State private var copied: String?

    /// Dört sözcüklü Cloudflare adresi tek satıra sığar.
    static let sheetWidth: CGFloat = 600

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            address
            if let rule = tunnel.rule { login(rule) }
            HStack(spacing: 14) {
                qrCode
                dnsStatus
            }
            .fixedSize(horizontal: false, vertical: true)       // iki kart aynı yükseklikte

            if !tunnel.isPublished {
                Text(loc.t("dom.share.dnsWaitHint") + (AppSettings.load().notificationsEnabled ? " " + loc.t("dom.share.dnsWaitNotify") : ""))
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ending
            Text(loc.t("dom.share.awake")).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            buttons
        }
    }

    /// Süre yayındayken de değişir: kapanıp yeniden açılan paylaşım yeni bir adres alır, gönderilen bağlantı ölürdü.
    private var ending: some View {
        HStack(spacing: 8) {
            Image(systemName: "timer").foregroundColor(.secondary).accessibilityHidden(true)
            Text(tunnel.endsAt.map { String(format: loc.t("dom.share.endsAt"), loc.dayAndTime($0)) } ?? loc.t("dom.share.endsNever"))
            Spacer()
            Menu(loc.t("dom.share.change")) {
                ForEach(Tunnel.limits, id: \.self) { minutes in
                    Button(minutes == 0 ? loc.shareLimit(0) : String(format: loc.t("dom.share.endsIn"), loc.shareLimit(minutes))) {
                        tunnelManager.limit(tunnel.domainName, minutes: minutes)
                    }
                }
            }
            .fixedSize()
        }
        .font(.callout)
    }

    private var address: some View {
        let color: Color = tunnel.isPublished ? .green : .orange
        return VStack(alignment: .leading, spacing: 6) {
            Text(loc.t("dom.share.public")).font(.caption).foregroundColor(.secondary)
            // Bölünen adres elle kopyalanamaz, ekran görüntüsünden okunamaz: çok uzunsa küçülür.
            Text(url)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.6).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            ShareTarget(address: target)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .shareCard(color)
    }

    /// Tarayıcı ikisini de sorar. Yan yana dururken ad gözden kaçıyor, parola ad kutusuna yazılıyordu.
    private func login(_ rule: ShareRule) -> some View {
        HStack(spacing: 14) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                loginRow("dom.share.user", rule.user)
                loginRow("dom.share.pass", rule.password)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            copyButton("dom.share.copyAll", "\(url)\n" + String(format: loc.t("dom.share.login"), rule.user, rule.password))
                .fixedSize()
        }
        .fixedSize(horizontal: false, vertical: true)       // uzun değer kısalmaz, alt satıra geçer
        .padding(14)
        .shareCard()
    }

    private func loginRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(loc.t(label)).font(.caption).foregroundColor(.secondary)
            HStack(spacing: 6) {
                Text(value).font(.system(.body, design: .monospaced).weight(.medium)).textSelection(.enabled)
                Button { copy(value, label) } label: { copyIcon(label) }
                    .buttonStyle(.borderless)
                    .help(loc.t("common.copy")).accessibilityLabel(loc.t("common.copy") + ": " + loc.t(label))
            }
        }
    }

    private func copyButton(_ title: String, _ text: String) -> some View {
        Button { copy(text, title) } label: { Label { Text(loc.t(title)) } icon: { copyIcon(title) } }
    }

    /// Kopyalanınca onay işaretine döner. Simge satırdan yüksektir, sınırlanmazsa düğmeyi büyütür.
    private func copyIcon(_ button: String) -> some View {
        Image(systemName: copied == button ? "checkmark" : "doc.on.doc").frame(width: 14, height: 14)
    }

    private func copy(_ text: String, _ button: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = button
        AccessibilityNotification.Announcement(loc.t("dom.share.copied")).post()
    }

    /// Erken okutulursa telefon "böyle bir adres yok" yanıtını bir dakika saklar; kod o yüzden soluk durur.
    @ViewBuilder
    private var qrCode: some View {
        if let qr = Self.qrImage(for: url) {
            VStack(spacing: 8) {
                // Karekod beyaz zemin ister; koyu arayüzde kendi kutusunda durur.
                Image(nsImage: qr).interpolation(.none)
                    .resizable().frame(width: 132, height: 132)
                    .opacity(tunnel.isPublished ? 1 : 0.25)
                    .padding(8)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Text(loc.t(tunnel.isPublished ? "dom.share.qr" : "dom.share.qrWait"))
                    .font(.caption).foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(width: 184).frame(maxHeight: .infinity)
            .shareCard()
        }
    }

    private var dnsStatus: some View {
        VStack(spacing: 0) {
            dnsRow {
                if tunnel.isPublished {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                } else {
                    ProgressView().controlSize(.small)
                }
            } text: {
                Text(loc.t(tunnel.isPublished ? "dom.share.dnsDone" : "dom.share.dnsWait")).fontWeight(.semibold)
            } status: {
                if !tunnel.isPublished { Text(tunnel.startedAt, style: .timer).monospacedDigit() }
            }
            ForEach(DNSServer.allCases, id: \.self) { server in
                let seen = tunnel.dns[server]
                Divider()
                dnsRow {
                    Image(systemName: seen == nil ? "clock" : seen == true ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundColor(seen == nil ? .secondary : seen == true ? .green : .orange)
                } text: {
                    Text(name(of: server))
                } status: {
                    Text(loc.t(seen == nil ? "dom.share.dnsAsking" : seen == true ? "dom.share.dnsYes" : "dom.share.dnsNo"))
                }
            }
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .shareCard()
    }

    /// Satırlar kartın yüksekliğini eşit paylaşır, simgeler aynı sütunda durur.
    private func dnsRow(@ViewBuilder icon: () -> some View, @ViewBuilder text: () -> some View,
                        @ViewBuilder status: () -> some View) -> some View {
        HStack(spacing: 10) {
            icon().frame(width: 16)
            text().lineLimit(1)
            Spacer(minLength: 8)
            status().foregroundColor(.secondary).multilineTextAlignment(.trailing).lineLimit(1)
        }
        .frame(maxHeight: .infinity)
    }

    private func name(of server: DNSServer) -> String {
        switch server {
        case .thisMac:    return loc.t("dom.share.thisMac")
        case .cloudflare: return "Cloudflare DNS"
        case .google:     return "Google DNS"
        case .openDNS:    return "OpenDNS"
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            copyButton("dom.share.copy", url)
            // Bu Mac adresi görmeden açılırsa tarayıcı da "yok" yanıtını bir dakika saklar.
            Button { if let u = URL(string: url) { NSWorkspace.shared.open(u) } } label: {
                Label(loc.t("common.open"), systemImage: "safari")
            }
            .disabled(tunnel.dns[.thisMac] == nil)
            Spacer()
            Button(role: .destructive) {
                Task { await tunnelManager.stop(domainName: tunnel.domainName); dismiss() }
            } label: {
                Text(loc.t("dom.share.stop")).foregroundColor(.red)
            }
            // Kapat, yayını SÜRDÜREREK pencereyi kapatır.
            Button(loc.t("common.close")) { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - QR

    /// Adresi QR koduna çevirir — telefondan denemek için. CoreImage sistemde var,
    /// ek bağımlılık getirmez.
    static func qrImage(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let ci = filter.outputImage else { return nil }
        // Üretilen görüntü ~25×25 piksel; ekranda bulanmaması için ölçeklenir.
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}
