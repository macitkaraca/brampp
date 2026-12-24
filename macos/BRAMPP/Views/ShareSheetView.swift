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
    @Environment(\.dismiss) private var dismiss

    let domain: Domain

    @State private var isWorking = false
    @State private var isInstalling = false
    /// Önkoşul denetimi: sayfa açılır açılmaz koşar, düğme buna göre kilitlenir.
    @State private var block: TunnelManager.ShareBlock?
    @State private var isChecking = true
    /// `nil`: parola istenmez (varsayılan)
    @State private var password: String?

    private var tunnel: Tunnel? { tunnelManager.tunnel(for: domain.name) }

    /// Engel nedeninin okunur karşılığı.
    private func blockText(_ b: TunnelManager.ShareBlock) -> String {
        switch b {
        case .domainDisabled:        return loc.t("dom.share.blockDisabled")
        case .webServerDown(let n):  return String(format: loc.t("dom.share.blockServer"), n)
        case .appDown:               return loc.t("dom.share.blockApp")
        case .passwordFailed:        return loc.t("dom.share.blockPassword")
        case .ownPassword(let all):  return loc.t(all ? "dom.share.blockOwnPassword" : "dom.share.blockExemptPassword")
        case .noAddress:             return loc.t("dom.share.blockAddress")
        }
    }

    private func recheck() async {
        isChecking = true
        block = await TunnelManager.shareBlockReason(for: domain)
        isChecking = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header

            if !TunnelManager.isCloudflaredInstalled {
                notInstalled
            } else if let t = tunnel, let url = t.publicURL {
                LiveShareView(tunnel: t, url: url, target: TunnelManager.displayOrigin(for: domain))
            } else if isWorking || tunnel?.state == .starting {
                starting
            } else {
                consent
            }
        }
        .padding(22)
        .frame(width: 460)
        .task { await recheck() }       // sayfa başına bir kez: onay ekranında dursaydı her dönüşte engelin nedenini silerdi
    }

    /// Başlık — yayın durumunu rozetle gösterir, gövdeyi okumadan anlaşılsın.
    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: isLive ? "antenna.radiowaves.left.and.right"
                                     : "antenna.radiowaves.left.and.right.slash")
                .font(.title2)
                .foregroundColor(tunnel?.isPublished == true ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(loc.t("dom.share.title")).font(.title3.bold())
                Text(domain.name).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            if let tunnel, isLive { ShareBadge(isPublished: tunnel.isPublished) }
        }
    }

    private var isLive: Bool { tunnel?.publicURL != nil }

    // MARK: - Durumlar

    private var consent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let b = block {
                // Çalışmayan siteyi paylaşmak ziyaretçiye boş bir adres verir; bu,
                // bağlantıyı gönderdikten sonra fark edilen sessiz bir hatadır.
                VStack(alignment: .leading, spacing: 8) {
                    Label(loc.t("dom.share.blocked"), systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.bold()).foregroundColor(.orange)
                    Text(blockText(b)).font(.callout).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(Color.orange.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Text(loc.t(password == nil ? "dom.share.warn" : "dom.share.warnPassword"))
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                Text(loc.t("dom.share.target")).font(.caption).foregroundColor(.secondary)
                Text(TunnelManager.displayOrigin(for: domain))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }

            if block == nil || block == .ownPassword(asksEveryone: true) { passwordFields }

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
                        let ok = await tunnelManager.start(domain: domain, password: password)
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
                .disabled(block != nil || isChecking || password.map(ShareRule.isValid) == false)
            }
        }
    }

    @ViewBuilder
    private var passwordFields: some View {
        Toggle(loc.t("dom.share.password"), isOn: Binding(
            get: { password != nil }, set: {
                password = $0 ? ShareRule.randomPassword() : nil
                if block == .ownPassword(asksEveryone: true) { block = nil }
            }))
        if password != nil {
            HStack(spacing: 8) {
                Text(loc.t("share.user")).font(.system(.callout, design: .monospaced)).foregroundColor(.secondary)
                TextField("", text: Binding(get: { password ?? "" }, set: { password = $0 }))
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced)).frame(width: 170)
            }
            Text(loc.t(password.map(ShareRule.isValid) == true ? "dom.share.passwordHint" : "dom.share.passwordInvalid"))
                .font(.caption).foregroundColor(password.map(ShareRule.isValid) == true ? .secondary : .red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var starting: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc.t("dom.share.starting")).foregroundColor(.primary)
                    // Bekleme boyunca ne olduğunu söyle: boş bir çubuk, tünelin
                    // kilitlendiği izlenimi veriyordu. Gerçekte 7–10 sn sürüyor.
                    Text(loc.t("dom.share.startingHint"))
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
            }
            HStack(spacing: 6) {
                Text(loc.t("dom.share.target")).font(.caption).foregroundColor(.secondary)
                Text(TunnelManager.displayOrigin(for: domain))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Divider()
            HStack {
                Spacer()
                Button(loc.t("common.cancel")) {
                    Task { await tunnelManager.stop(domainName: domain.name); dismiss() }
                }
            }
        }
    }

    private var notInstalled: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(loc.t("dom.share.needsCf")).foregroundColor(.secondary)
            Text("brew install cloudflared").font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
            HStack {
                Button(loc.t("common.cancel")) { dismiss() }
                Spacer()
                Button(isInstalling ? loc.t("dom.share.starting") : loc.t("dom.share.install")) {
                    Task {
                        isInstalling = true
                        _ = await Shell.bashAsync("\(PathConfig.brew) install cloudflared")
                        isInstalling = false
                    }
                }
                .disabled(isInstalling)
            }
        }
    }
}

/// Adres DNS'e yazılana kadar "yayında" demek yanlıştır: o sırada hiçbir yerde açılmaz.
struct ShareBadge: View {
    @EnvironmentObject var loc: Localizer
    let isPublished: Bool

    var body: some View {
        let color: Color = isPublished ? .green : .orange
        Text(loc.t(isPublished ? "dom.share.badgeLive" : "dom.share.badgeWait"))
            .font(.caption2.bold())
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.18))
            .foregroundColor(color)
            .clipShape(Capsule())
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

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Adres SEÇİLEBİLİR ve tam genişlikte: sözcük ortasından kırılan bir URL
            // elle kopyalanamaz, ekran görüntüsünden okunamaz.
            VStack(alignment: .leading, spacing: 5) {
                Text(loc.t("dom.share.public"))
                    .font(.caption).foregroundColor(.secondary)
                Text(url)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(Color.orange.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 6) {
                Text(loc.t("dom.share.target")).font(.caption).foregroundColor(.secondary)
                Text(target)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }

            if let rule = tunnel.rule {
                Text(String(format: loc.t("dom.share.login"), rule.user, rule.password))
                    .font(.callout).textSelection(.enabled)
            }

            HStack(alignment: .top, spacing: 18) {
                qrCode
                dnsStatus
            }

            if !tunnel.isPublished {
                Text(loc.t("dom.share.dnsWaitHint") + (AppSettings.load().notificationsEnabled ? " " + loc.t("dom.share.dnsWaitNotify") : ""))
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            buttons
        }
    }

    /// Erken okutulursa telefon "böyle bir adres yok" yanıtını bir dakika saklar; kod o yüzden soluk durur.
    @ViewBuilder
    private var qrCode: some View {
        if let qr = Self.qrImage(for: url) {
            VStack(spacing: 8) {
                // Karekod beyaz zemin ister; koyu arayüzde kendi kartında durur.
                Image(nsImage: qr).interpolation(.none)
                    .resizable().frame(width: 124, height: 124)
                    .padding(10)
                    .opacity(tunnel.isPublished ? 1 : 0.25)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(loc.t(tunnel.isPublished ? "dom.share.qr" : "dom.share.qrWait"))
                    .font(.caption2).foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(width: 144)
            }
        }
    }

    private var dnsStatus: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !tunnel.isPublished {
                HStack(alignment: .top, spacing: 8) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loc.t("dom.share.dnsWait")).fixedSize(horizontal: false, vertical: true)
                        Text(tunnel.startedAt, style: .timer).monospacedDigit().foregroundColor(.secondary)
                    }
                }
            }
            ForEach(DNSServer.allCases, id: \.self) { server in
                let seen = tunnel.dns[server]
                HStack(spacing: 6) {
                    Image(systemName: seen == nil ? "clock" : seen == true ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundColor(seen == nil ? .secondary : seen == true ? .green : .orange)
                        .frame(width: 14)
                    Text(name(of: server))
                    Spacer()
                    Text(loc.t(seen == nil ? "dom.share.dnsAsking" : seen == true ? "dom.share.dnsYes" : "dom.share.dnsNo"))
                        .foregroundColor(.secondary)
                }
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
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
            Button(loc.t("dom.share.copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url, forType: .string)
                copied = true
            }
            // Bu Mac adresi görmeden açılırsa tarayıcı da "yok" yanıtını bir dakika saklar.
            Button(loc.t("common.open")) {
                if let u = URL(string: url) { NSWorkspace.shared.open(u) }
            }
            .disabled(tunnel.dns[.thisMac] == nil)
            if copied {
                Label(loc.t("dom.share.copied"), systemImage: "checkmark")
                    .font(.caption).foregroundColor(.green)
                    .transition(.opacity)
            }
            Spacer()
            Button(loc.t("dom.share.stop"), role: .destructive) {
                Task { await tunnelManager.stop(domainName: tunnel.domainName); dismiss() }
            }
            // Kapat, yayını SÜRDÜREREK pencereyi kapatır.
            Button(loc.t("common.close")) { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .animation(.easeOut(duration: 0.15), value: copied)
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
