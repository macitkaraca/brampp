import Foundation

/// Kurulum penceresinin günlüğü: komutu sahte terminalde çalıştırır, ekranda görüneni pencereye verir.
@MainActor
final class TerminalLog {
    private var screen = TerminalScreen()
    /// Artık değişmeyecek metin
    private var settled: String
    private let show: (String) -> Void
    private let controller = Shell.PTYController()
    private var refresh: Task<Void, Never>?

    /// - Parameter text: pencerede duran metin; komutun çıktısı altına eklenir.
    init(after text: String, show: @escaping (String) -> Void) {
        settled = text
        self.show = show
    }

    func run(_ command: String, onPrompt: ((String) -> Void)? = nil) async -> Shell.Result {
        let result = await Shell.streamBashPTY(command, controller: controller, onOutput: { self.write($0) }, onPrompt: onPrompt)
        refresh?.cancel()
        screen.moveToNewLine()
        draw()
        return result
    }

    /// Bekleyen sorunun yanıtı. Pencerede kendi satırında görünür.
    func answer(_ text: String) {
        controller.send(text)
        screen.moveToNewLine()
        write("> \(text)\n")
    }

    /// Homebrew saniyede yirmi kez çizer; pencerenin on kez yenilenmesi yeter.
    private func write(_ output: String) {
        screen.write(output)
        settled += screen.takeSettled()
        guard refresh == nil else { return }
        refresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard let self, !Task.isCancelled else { return }
            self.refresh = nil
            self.draw()
        }
    }

    private func draw() { show(settled + screen.text) }
}
