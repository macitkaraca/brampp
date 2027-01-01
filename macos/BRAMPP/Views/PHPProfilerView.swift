import SwiftUI
import AppKit

/// PHP profilleyici penceresi — Xdebug'ın profil kipini yönetir, çıktıları listeler.
struct PHPProfilerView: View {
    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var phpExtensionManager: PHPExtensionManager

    @State private var showClearAlert = false

    @State private var isOn = false
    @State private var isAlways = false

    var body: some View {
        SettingsWindow(title: loc.t("php.prof.title"), subtitle: "Xdebug · " + phpExtensionManager.selectedPHPVersion.displayName, icon: "ladybug",
                       note: phpExtensionManager.isXdebugReady ? loc.t("php.set.note") : nil,
                       canSave: isOn != phpExtensionManager.profilerEnabled || isOn && isAlways != phpExtensionManager.profilerAlwaysOn,
                       save: { phpExtensionManager.setProfiler(enabled: isOn, alwaysOn: isAlways) }) {
            VStack(alignment: .leading, spacing: 12) {
                // Açık kalmışsa Xdebug kapalıyken de kapatılabilsin
                if phpExtensionManager.isXdebugReady || phpExtensionManager.profilerEnabled {
                    controls
                } else {
                    Label(loc.t("php.prof.needsXdebug"), systemImage: "info.circle")
                        .font(.callout).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                profileList
            }
        }
        .onAppear {
            phpExtensionManager.refreshProfiler()
            isOn = phpExtensionManager.profilerEnabled
            isAlways = phpExtensionManager.profilerAlwaysOn
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(loc.t("php.prof.desc"))
                .font(.callout).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(loc.t("php.prof.enable"), isOn: $isOn)
            Toggle(loc.t("php.prof.always"), isOn: $isAlways).disabled(!isOn)
            Text(loc.t("php.prof.alwaysNote"))
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isOn, !isAlways {
                Text(loc.t("php.prof.howTrigger"))
                    .font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var profileList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(loc.t("php.prof.files")).font(.subheadline.bold())
                Text("(\(phpExtensionManager.profiles.count))").foregroundColor(.secondary)
                Spacer()
                Button(loc.t("php.prof.folder")) {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: PHPProfiler.outputDir)
                }.buttonStyle(.borderless)
                if !phpExtensionManager.profiles.isEmpty {
                    Button(loc.t("php.prof.clear"), role: .destructive) { showClearAlert = true }
                        .buttonStyle(.borderless)
                }
            }

            if phpExtensionManager.profiles.isEmpty {
                Text(loc.t("php.prof.none")).font(.callout).foregroundColor(.secondary)
            } else {
                ForEach(phpExtensionManager.profiles.prefix(12)) { f in
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text").foregroundColor(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(f.name).font(.system(size: 12, design: .monospaced))
                                .lineLimit(1).truncationMode(.middle)
                            Text("\(f.sizeText) · \(f.modified.formatted(date: .omitted, time: .standard))")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(loc.t("common.open")) { open(f) }.buttonStyle(.borderless)
                        Button(action: { phpExtensionManager.deleteProfile(f) }) {
                            Image(systemName: "trash").foregroundColor(.red)
                        }.buttonStyle(.borderless)
                    }
                    .padding(.vertical, 3)
                }
                if phpExtensionManager.profiles.count > 12 {
                    Text(String(format: loc.t("php.prof.more"),
                                phpExtensionManager.profiles.count - 12))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .alert(loc.t("php.prof.clearTitle"), isPresented: $showClearAlert) {
            Button(loc.t("common.cancel"), role: .cancel) { }
            Button(loc.t("php.prof.clear"), role: .destructive) {
                phpExtensionManager.clearProfiles()
            }
        } message: {
            Text(loc.t("php.prof.clearMsg"))
        }
    }

    /// Cachegrind okuyucusu varsa onunla, yoksa Finder'da göster — ham dosyayı
    /// varsayılan uygulamada açmak metin editöründe anlamsız bir çıktı verirdi.
    private func open(_ f: PHPProfiler.ProfileFile) {
        if let viewer = PHPProfiler.viewerPath {
            let url = URL(fileURLWithPath: viewer)
            if viewer.hasSuffix(".app") {
                NSWorkspace.shared.open([URL(fileURLWithPath: f.path)],
                                        withApplicationAt: url,
                                        configuration: NSWorkspace.OpenConfiguration())
            } else {
                Task { _ = await Shell.bashAsync("\(Shell.quote(viewer)) \(Shell.quote(f.path)) &") }
            }
        } else {
            NSWorkspace.shared.selectFile(f.path, inFileViewerRootedAtPath: PHPProfiler.outputDir)
        }
    }
}
