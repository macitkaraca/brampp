import SwiftUI

/// Ayar pencerelerinin ortak kabuğu: başlık, içerik, İptal ve Kaydet. Değişiklik ancak Kaydet'le uygulanır.
struct SettingsWindow<Content: View>: View {
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss

    let title: String
    let subtitle: String
    let icon: String
    var note: String?
    let canSave: Bool
    /// `false`: kaydedilemedi, pencere açık kalır.
    let save: () -> Bool
    @ViewBuilder let content: () -> Content

    @State private var hasFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title2).foregroundColor(.accentColor).frame(width: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).foregroundColor(.secondary)
                }
            }
            .padding(20)
            Divider()
            ScrollView { content().padding(20).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 460).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(spacing: 10) {
                Text(hasFailed ? loc.t("set.saveFailed") : note ?? "")
                    .font(.caption).foregroundColor(hasFailed ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(loc.t("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(loc.t("common.save")) { if save() { dismiss() } else { hasFailed = true } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(16)
        }
        .frame(width: 540)
    }
}

/// Ayar adı, açıklaması ve sağında kutusu
struct SettingRow<Field: View>: View {
    let name: String
    let description: String
    @ViewBuilder let field: () -> Field

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(.body, design: .monospaced))
                Text(description).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            field().labelsHidden().frame(width: 190, alignment: .trailing)
        }
    }
}

/// my.cnf, postgresql.conf ya da redis.conf
struct DatabaseSettingsSheet: View {
    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var serviceManager: ServiceManager

    let service: Service
    let config: DatabaseConfig

    @State private var settings: [PGSetting]
    private let shown: [PGSetting]

    init(service: Service, config: DatabaseConfig) {
        self.service = service
        self.config = config
        shown = config.settings(in: FileHelper.readString(config.path))
        _settings = State(initialValue: shown)
    }

    var body: some View {
        SettingsWindow(title: String(format: loc.t("db.set.title"), service.name), subtitle: config.fileName, icon: "gearshape",
                       note: service.status == .running ? String(format: loc.t("db.set.note"), service.name) : nil,
                       canSave: settings.map(\.value) != shown.map(\.value), save: save) {
            VStack(spacing: 14) {
                ForEach($settings) { $setting in
                    SettingRow(name: setting.name, description: loc.t(setting.description)) {
                        TextField(setting.name, text: $setting.value).textFieldStyle(.roundedBorder)
                    }
                }
            }
        }
    }

    private func save() -> Bool {
        guard config.save(settings, shown: shown) else {
            serviceManager.log(key: "log.db.confFailed", args: [config.path], type: .error)
            return false
        }
        serviceManager.log(key: "log.db.confSaved", args: [config.fileName], type: .success)
        if service.status == .running { serviceManager.restartService(service) }
        return true
    }
}

/// php.ini'nin sık değişen ayarları
struct PHPIniSheet: View {
    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var manager: PHPExtensionManager
    @State private var draft: [PHPIniSetting] = []

    private var changes: [(setting: PHPIniSetting, value: String)] {
        zip(draft, manager.phpIniSettings).filter { $0.currentValue != $1.currentValue }.map { ($0.0, $0.0.currentValue) }
    }

    var body: some View {
        SettingsWindow(title: loc.t("ext.iniSettings"), subtitle: manager.selectedPHPVersion.displayName, icon: "gearshape",
                       note: loc.t("php.set.note"), canSave: !changes.isEmpty, save: { manager.updatePHPIniSettings(changes) }) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Text(loc.t("ini.recommendedHint")).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(loc.t("ini.recommended")) { for i in draft.indices { draft[i].currentValue = draft[i].recommended } }
                        .disabled(draft.allSatisfy { $0.currentValue == $0.recommended })
                }
                Divider()
                ForEach($draft) { $setting in
                    SettingRow(name: setting.name, description: loc.t(setting.description)) {
                        Picker(setting.name, selection: $setting.currentValue) {
                            // Dosyada listede olmayan bir değer yazabilir; kutu boş görünmesin.
                            ForEach(setting.options.contains(setting.currentValue) ? setting.options : [setting.currentValue] + setting.options, id: \.self) { Text($0) }
                        }
                    }
                }
            }
        }
        .onAppear {
            manager.loadPHPIniSettings()        // dosya bu arada elle ya da yeni kurulumla değişmiş olabilir
            draft = manager.phpIniSettings
        }
    }
}
