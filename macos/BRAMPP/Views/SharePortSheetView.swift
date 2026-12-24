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
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.title2).foregroundColor(.orange)
                Text(loc.t("share.port.title")).font(.title3.bold())
                Spacer()
                if let t = tunnel, t.isLive { ShareBadge(isPublished: t.isPublished) }
            }

            if let t = tunnel, let url = t.publicURL {
                LiveShareView(tunnel: t, url: url, target: t.origin)
            } else {
                form
            }
        }
        .padding(22)
        .frame(width: 460)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(loc.t("share.port.hint"))
                .font(.callout).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text(loc.t("share.port.label"))
                TextField("5173", text: $portText)
                    .frame(width: 90)
                    .disabled(isWorking)
                    .onChange(of: portText) { refusal = nil }
            }

            if let r = refusal {
                Label(refusalText(r), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(loc.t("dom.share.warn"))
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button(loc.t("common.cancel")) {
                    // Yalnız pencereyi kapatmak yetmez: başlatma arkada sürer ve port internete açılırdı.
                    if isWorking, let p = port { Task { await tunnelManager.stop(domainName: TunnelManager.portKey(p)) } }
                    dismiss()
                }
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button(loc.t("dom.share.start")) {
                    guard let p = port else { refusal = .outOfRange; return }
                    Task {
                        isWorking = true
                        let ok = await tunnelManager.startPort(p)
                        isWorking = false
                        if !ok { refusal = tunnelManager.lastPortRefusal ?? .notListening }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(port == nil || isWorking)
            }
        }
    }
}
