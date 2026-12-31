import SwiftUI

/// BRAMPP'ta alan adı olarak kayıtlı OLMAYAN bir yerel HTTP portunu paylaşma sayfası.
///
/// Kullanım hâli: `npm run dev` 5173'te ayakta ama proje henüz bir alan adına
/// bağlanmamış ve müşteriye hemen gösterilmesi gerekiyor.
struct SharePortSheetView: View {
    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var tunnelManager: TunnelManager
    @Environment(\.dismiss) private var dismiss

    @State private var portText = ""
    @State private var isWorking = false
    @State private var refusal: TunnelManager.PortRefusal?
    @AppStorage("shareMinutes") private var minutes = 0         // `ShareSheetView` ile ortak

    private var port: Int? { Int(portText.trimmingCharacters(in: .whitespaces)) }
    private var tunnel: Tunnel? {
        guard let p = port else { return nil }
        return tunnelManager.tunnel(for: TunnelManager.portKey(p))
    }

    private func refusalText(_ r: TunnelManager.PortRefusal) -> String {
        switch r {
        case .outOfRange:            return loc.t("share.port.range")
        case .reservedService(let n): return String(format: loc.t("share.port.reserved"), n)
        case .notListening:          return loc.t("share.port.closed")
        case .noAddress:             return loc.t("dom.share.blockAddress")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ShareHeader(title: loc.t("share.port.title"), subtitle: nil, tunnel: tunnel)

            if let t = tunnel, let url = t.publicURL {
                LiveShareView(tunnel: t, url: url, target: t.origin)
            } else {
                form
            }
        }
        .padding(24)
        .frame(width: LiveShareView.sheetWidth)
        .interactiveDismissDisabled(isWorking)
        .closesWhenShareEnds(tunnel, dismiss)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Text(loc.t("share.port.hint"))
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(loc.t("share.port.label"))
                    TextField("5173", text: $portText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .disabled(isWorking)
                        .onChange(of: portText) { refusal = nil }
                }
                Divider()
                ShareLimitRow(minutes: $minutes).disabled(isWorking)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .shareCard()

            ShareNotice(title: refusal == nil ? nil : loc.t("share.port.refused"), text: refusal.map(refusalText) ?? loc.t("dom.share.warn"))

            Divider()
            HStack {
                Button(loc.t("common.cancel")) {
                    // Yalnız pencereyi kapatmak yetmez: başlatma arkada sürer ve port internete açılırdı.
                    if isWorking, let p = port { Task { await tunnelManager.stop(domainName: TunnelManager.portKey(p)) } }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button(loc.t("dom.share.start")) {
                    guard let p = port else { refusal = .outOfRange; return }
                    Task {
                        isWorking = true
                        refusal = nil
                        let ok = await tunnelManager.startPort(p, minutes: minutes)
                        isWorking = false
                        if !ok { refusal = tunnelManager.lastPortRefusal }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(port == nil || isWorking)
            }
        }
    }
}
