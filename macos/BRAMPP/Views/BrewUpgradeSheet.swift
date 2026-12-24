import SwiftUI

/// Yükseltmeden önceki onay: hangi paketler değişecek, hangi hizmetler yeniden başlayacak ve
/// MariaDB'nin verisine ne olacak. Hizmetler sekmesi ile Ayarlar → Homebrew ortak kullanır.
struct BrewUpgradeSheet: View {
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let plan: BrewUpdates.Plan
    /// Pencere açıkken başka yerden (Ayarlar, MCP) bir iş başlamış; onaylanan yükseltme çalışmazdı.
    var isBusy = false
    let onConfirm: () -> Void

    private var title: String {
        plan.names.isEmpty ? loc.t("brewup.tablesTitle") : String(format: loc.t("brewup.title"), plan.label)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)

            if !plan.packages.isEmpty {
                Divider()
                packageList
            }
            if !plan.added.isEmpty {
                note("link", String(format: loc.t("brewup.added"), plan.added.joined(separator: ", ")))
            }
            if let obstacle = plan.obstacle {
                note("xmark.octagon.fill", text(of: obstacle)).foregroundColor(.red)
            } else {
                consequences
            }
            if isBusy { note("hourglass", loc.t("brewup.busy")).foregroundColor(.orange) }

            Divider()
            HStack {
                Spacer()
                Button(loc.t("common.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(loc.t("brewup.start")) { onConfirm(); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.obstacle != nil || isBusy)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    @ViewBuilder
    private var consequences: some View {
        if plan.isPartial {
            note("questionmark.circle", loc.t("brewup.partial"))
        }
        if !plan.builtFromSource.isEmpty {
            note("hammer", String(format: loc.t("brewup.source"), plan.builtFromSource.joined(separator: ", ")))
        }
        if !plan.restarts.isEmpty {
            note("arrow.clockwise", String(format: loc.t("brewup.restarts"), plan.restarts.joined(separator: ", ")))
        }
        if plan.includesMariaDB {
            note("externaldrive", loc.t(plan.names.isEmpty ? "brewup.mariadbTables" : "brewup.mariadb"))
        }
        if !plan.casualties.isEmpty {
            note("exclamationmark.triangle", String(format: loc.t("brewup.casualties"), plan.casualties.map(text(of:)).joined(separator: ", ")))
                .foregroundColor(.orange)
        }
        if !plan.unverified.isEmpty {
            note("questionmark.circle", String(format: loc.t("brewup.unverified"), plan.unverified.joined(separator: ", ")))
        }
    }

    /// "curl (sabitlenmiş; PHP 8.4 de açılmaz)"
    private func text(of casualty: BrewUpdates.Casualty) -> String {
        let services = casualty.services.isEmpty ? "" : "; " + String(format: loc.t("brewup.casualty.services"), casualty.services.joined(separator: ", "))
        return "\(casualty.name) (\(loc.t(casualty.isPinned ? "brewup.casualty.pinned" : "brewup.casualty.noNewer"))\(services))"
    }

    private var packageList: some View {
        let rows = VStack(spacing: 5) {
            ForEach(plan.packages) { p in
                HStack(spacing: 8) {
                    Text(p.name).font(.system(.callout, design: .monospaced))
                    Spacer()
                    Text(p.current.isEmpty ? String(format: loc.t("brewup.new"), p.latest) : "\(p.current) → \(p.latest)")
                        .font(.caption.monospaced()).foregroundColor(.secondary)
                }
            }
        }
        // Uzun bağımlılık listeleri pencereyi ekrandan taşırmasın.
        return Group {
            if plan.packages.count > 9 { ScrollView { rows.padding(.trailing, 10) }.frame(height: 200) } else { rows }
        }
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).frame(width: 18)
            Text(text).font(.callout).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func text(of obstacle: BrewUpdates.Obstacle) -> String {
        switch obstacle {
        case .previewFailed(let reason):
            return String(format: loc.t("brewup.obstacle.preview"), reason)
        case .replaces(let service, let package, let version, let command):
            return String(format: loc.t("brewup.obstacle.replaces"), service, package, version, command)
        case .mariaDBUnreachable(let reason):
            return String(format: loc.t("brewup.obstacle.mariadb"), reason)
        case .pinned(let package):
            return String(format: loc.t("brewup.obstacle.pinned"), package)
        }
    }
}

extension View {
    /// Onay penceresi ve ardından yükseltme. İş, pencere KAPANDIKTAN sonra başlar: ilerleme
    /// penceresi aynı anda açılmak isteseydi macOS ikincisini göstermezdi.
    func brewUpgradeSheet(_ plan: Binding<BrewUpdates.Plan?>, brew: BrewUpdatesManager, serviceManager: ServiceManager) -> some View {
        modifier(BrewUpgradeSheetModifier(plan: plan, brew: brew, serviceManager: serviceManager))
    }
}

private struct BrewUpgradeSheetModifier: ViewModifier {
    @Binding var plan: BrewUpdates.Plan?
    @ObservedObject var brew: BrewUpdatesManager
    @ObservedObject var serviceManager: ServiceManager
    @State private var approved: BrewUpdates.Plan?

    func body(content: Content) -> some View {
        content.sheet(item: $plan, onDismiss: {
            guard let approved else { return }
            self.approved = nil
            Task { await brew.upgrade(approved, serviceManager: serviceManager) }
        }) { shown in
            BrewUpgradeSheet(plan: shown, isBusy: serviceManager.isInstalling || brew.isUpgrading) { approved = shown }
        }
    }
}
