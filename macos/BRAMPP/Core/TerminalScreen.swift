import Foundation

/// Bir programın sahte terminale yazdıklarını, gerçek bir terminalde görünecek metne çevirir.
///
/// Homebrew birkaç paketi aynı anda indirir ve satırlarını saniyede yirmi kez YERİNDE yeniden çizer: imleci yukarı taşır, üstüne yazar,
/// kalanı siler. Çıktı satır satır eklenseydi günlük aynı paketlerle dolardı.
struct TerminalScreen {
    /// Boyutu verilmeyen terminal 0×0'dır: Homebrew ona ilerleme çubuğu çizmez, yalnızca biten paketi yazar. Genişlik kurulum
    /// penceresine, sona eklenen yüzdeyle birlikte sığar.
    static let rows = 40, columns = 100

    private enum State { case text, escape, control(String), string, stringEnd, charset }

    /// Her hücre bir harftir; üstüne eklenen işaretle birlikte (✔︎ iki parçadır).
    private var lines: [[String]] = [[]]
    private var row = 0, column = 0
    private var saved = (row: 0, column: 0)
    /// Kaçış dizisi iki okumaya bölünmüş olabilir.
    private var state = State.text

    /// İmleç bu satırın üstüne çıkamaz.
    private var top: Int { max(0, lines.count - Self.rows) }

    mutating func write(_ text: String) {
        for scalar in text.unicodeScalars { write(scalar) }
    }

    /// Ekranda görünen metin.
    var text: String { lines.map { Self.render($0) }.joined(separator: "\n") }

    /// Ekranın üstünden çıkan satırlar bir daha değişmez: ekrandan alınır, her çizimde yeniden üretilmez.
    mutating func takeSettled() -> String {
        let count = top
        guard count > 0 else { return "" }
        let settled = lines[..<count].map { Self.render($0) + "\n" }.joined()
        lines.removeFirst(count)
        row -= count
        saved.row = max(0, saved.row - count)
        return settled
    }

    /// Bundan sonra yazılan, ekrandakilerin üstüne değil altına gelir.
    mutating func moveToNewLine() {
        row = lines.count - 1
        column = 0
        if !lines[row].isEmpty { lines.append([]); row += 1 }
    }

    private static func render(_ line: [String]) -> String {
        let end = (line.lastIndex { $0 != " " } ?? -1) + 1
        return DownloadProgress.withPercent(line[..<end].joined())
    }

    private mutating func write(_ s: Unicode.Scalar) {
        switch state {
        case .text:
            switch s {
            case "\u{1B}": state = .escape
            case "\n", "\u{0B}", "\u{0C}": column = 0; row += 1; if row == lines.count { lines.append([]) }
            case "\r": column = 0
            case "\u{08}": column = max(0, column - 1)
            case "\t": column = (column / 8 + 1) * 8
            default: if s.properties.generalCategory != .control { put(s) }
            }
        case .escape:
            switch s {
            case "[": state = .control("")
            case "]", "P", "X", "^", "_": state = .string
            case "(", ")", "*", "+", "#", "%": state = .charset
            case "7": saved = (row, column); state = .text
            case "8": restore(); state = .text
            case "M": row = max(top, row - 1); state = .text
            default: state = .text
            }
        case .control(let parameters):
            if (0x20...0x3F).contains(s.value) { state = .control(parameters + String(s)) } else {
                state = .text
                run(s, parameters)
            }
        // Pencere başlığı, bağlantı gibi görünmeyen metin: BEL ya da ESC \ ile biter.
        case .string:
            if s == "\u{07}" { state = .text } else if s == "\u{1B}" { state = .stringEnd } else if s == "\n" { state = .text; write(s) }
        case .stringEnd:
            state = s == "\\" ? .text : .escape
            if s != "\\" { write(s) }
        case .charset: state = .text
        }
    }

    private mutating func put(_ s: Unicode.Scalar) {
        if s.properties.isGraphemeExtend, column > 0, column <= lines[row].count { return lines[row][column - 1].unicodeScalars.append(s) }
        pad(to: column)
        if column < lines[row].count { lines[row][column] = String(s) } else { lines[row].append(String(s)) }
        column += 1
    }

    private mutating func pad(to count: Int) {
        while lines[row].count < count { lines[row].append(" ") }
    }

    private mutating func restore() {
        row = min(max(saved.row, top), lines.count - 1)
        column = saved.column
    }

    /// Renk ve ekran kipi komutları metni değiştirmez, yok sayılır.
    private mutating func run(_ command: Unicode.Scalar, _ parameters: String) {
        guard !parameters.contains(where: "?<=>".contains) else { return }
        let numbers = parameters.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        let first = numbers.first ?? 0, n = min(max(first, 1), 1000)
        func line(_ index: Int) -> Int { min(max(index, top), lines.count - 1) }
        switch command {
        case "A": row = line(row - n)
        case "B": row = line(row + n)
        case "C": column = min(column + n, max(column, Self.columns - 1))
        case "D": column = max(0, column - n)
        case "E": row = line(row + n); column = 0
        case "F": row = line(row - n); column = 0
        case "G", "`": column = n - 1
        case "d": row = line(top + n - 1)
        case "H", "f": row = line(top + n - 1); column = min(max(numbers.count > 1 ? numbers[1] : 1, 1), 1000) - 1
        case "J": eraseScreen(first)
        case "K": eraseLine(first)
        case "P": if column < lines[row].count { lines[row].removeSubrange(column..<min(column + n, lines[row].count)) }
        case "X": for i in column..<min(column + n, max(column, lines[row].count)) { lines[row][i] = " " }
        case "@": pad(to: column); lines[row].insert(contentsOf: Array(repeating: " ", count: n), at: column)
        case "s": saved = (row, column)
        case "u": restore()
        default: break
        }
    }

    private mutating func eraseLine(_ part: Int) {
        switch part {
        case 0: if column < lines[row].count { lines[row].removeSubrange(column...) }
        case 1: for i in 0..<min(column + 1, lines[row].count) { lines[row][i] = " " }
        default: lines[row] = []
        }
    }

    private mutating func eraseScreen(_ part: Int) {
        switch part {
        case 0: eraseLine(0); lines.removeSubrange((row + 1)...)
        case 1: eraseLine(1); for i in top..<row { lines[i] = [] }
        case 2: for i in top..<lines.count { lines[i] = [] }
        default: break
        }
    }
}

/// Homebrew indirme satırına yüzde yazmaz ("Downloading  12.3MB/ 21.3MB"), hesaplanıp sona eklenir.
enum DownloadProgress {
    private static let pattern = try! NSRegularExpression(
        pattern: #"Downloading +([0-9.]+) *([KMGT]?B)/ *([0-9.]+) *([KMGT]?B)$"#)

    static func withPercent(_ line: String) -> String {
        guard line.contains("Downloading "), let percent = percent(in: line) else { return line }
        return line + String(repeating: " ", count: 5 - min(percent.count, 4)) + percent
    }

    /// "%58"; İngilizcede "58%"
    private static func percent(in line: String) -> String? {
        guard let match = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        func bytes(_ number: Int) -> Double? {
            guard let value = Range(match.range(at: number), in: line).flatMap({ Double(line[$0]) }),
                  let unit = Range(match.range(at: number + 1), in: line)?.lowerBound else { return nil }
            return value * pow(1000, Double(["B", "K", "M", "G", "T"].firstIndex(of: String(line[unit])) ?? 0))
        }
        guard let done = bytes(1), let total = bytes(3), total > 0 else { return nil }
        return min(done / total, 1).formatted(.percent.precision(.fractionLength(0)).locale(Locale(identifier: Localizer.shared.code)))
    }
}
