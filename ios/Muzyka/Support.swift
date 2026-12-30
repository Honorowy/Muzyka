import Foundation
import SwiftUI
import UIKit

extension Color {
    static let brand = Color(red: 0.98, green: 0.176, blue: 0.282)
}

enum Persist {
    static func load<T: Decodable>(_ key: String, _ def: T) -> T {
        guard let d = UserDefaults.standard.data(forKey: key),
              let v = try? JSONDecoder().decode(T.self, from: d) else { return def }
        return v
    }
    static func store<T: Encodable>(_ key: String, _ v: T) {
        if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: key) }
    }
}

enum Dirs {
    static let root: URL = make(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Muzyka", isDirectory: true))
    static let audio: URL = make(root.appendingPathComponent("Audio", isDirectory: true))
    static let covers: URL = make(root.appendingPathComponent("Covers", isDirectory: true))

    private static func make(_ u: URL) -> URL {
        var url = u
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? url.setResourceValues(v)
        return url
    }
}

enum Config {
    static let defaultBase = "https://honorowy.github.io/Muzyka/"

    static var base: URL {
        var s = (UserDefaults.standard.string(forKey: "baseURL") ?? defaultBase).trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { s = defaultBase }
        if !s.hasSuffix("/") { s += "/" }
        return URL(string: s) ?? URL(string: defaultBase)!
    }

    /// Buduje adres pliku z ścieżki względnej (spacje, polskie znaki, ?v=… w okładkach).
    static func remote(_ rel: String) -> URL? {
        // Pełny adres (np. plik z wydania GitHuba) - używamy go wprost.
        if rel.hasPrefix("http://") || rel.hasPrefix("https://") {
            if let u = URL(string: rel) { return u }
            let allowed = CharacterSet.urlHostAllowed.union(.urlPathAllowed).union(.urlQueryAllowed)
                .union(CharacterSet(charactersIn: ":/?#[]@%"))
            return rel.addingPercentEncoding(withAllowedCharacters: allowed).flatMap { URL(string: $0) }
        }
        var path = rel
        var query: String? = nil
        if let q = rel.firstIndex(of: "?") {
            path = String(rel[..<q])
            query = String(rel[rel.index(after: q)...])
        }
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let enc = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let head = c.percentEncodedPath.hasSuffix("/") ? c.percentEncodedPath : c.percentEncodedPath + "/"
        c.percentEncodedPath = head + enc
        c.percentEncodedQuery = query
        return c.url
    }
}

// MARK: - formatowanie

func fmt(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "0:00" }
    let t = Int(s)
    return "\(t / 60):" + String(format: "%02d", t % 60)
}

func tot(_ s: Double) -> String {
    let m = Int((s / 60).rounded())
    return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
}

func plu(_ n: Int, _ a: [String]) -> String {
    if n == 1 { return a[0] }
    let m10 = n % 10
    let m100 = n % 100
    return (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) ? a[1] : a[2]
}

func nSongs(_ n: Int) -> String { "\(n) " + plu(n, ["utwór", "utwory", "utworów"]) }

func mbText(_ x: Int64) -> String {
    if x >= 1_000_000_000 {
        return String(format: "%.1f GB", Double(x) / 1e9).replacingOccurrences(of: ".", with: ",")
    }
    return "\(Int((Double(x) / 1e6).rounded())) MB"
}

func norm(_ s: String) -> String {
    s.lowercased()
        .folding(options: .diacriticInsensitive, locale: nil)
        .replacingOccurrences(of: "ł", with: "l")
}

private let artistSplitRegex = try! NSRegularExpression(pattern: "\\s*(?:,|&|\\s+(?:feat|ft)\\.?\\s|\\s+x\\s)\\s*", options: [.caseInsensitive])

let unknownArtist = "Nieznany wykonawca"

/// "A, B & C feat. D" -> ["A", "B", "C", "D"]
func artistNames(_ s: String) -> [String] {
    let ns = s as NSString
    let replaced = artistSplitRegex.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "\u{1}")
    var seen = Set<String>()
    var out: [String] = []
    for part in replaced.components(separatedBy: "\u{1}") {
        let n = part.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { continue }
        if seen.insert(norm(n)).inserted { out.append(n) }
    }
    return out.isEmpty ? [unknownArtist] : out
}

extension UIImage {
    func resized(maxSide: CGFloat) -> UIImage {
        let m = max(size.width, size.height)
        guard m > maxSide else { return self }
        let k = maxSide / m
        let ns = CGSize(width: size.width * k, height: size.height * k)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: ns, format: f).image { _ in
            self.draw(in: CGRect(origin: .zero, size: ns))
        }
    }
}


// MARK: - wyszukiwanie z poprawką literówek

func editDistance(_ a: [Character], _ b: [Character]) -> Int {
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    var prev = Array(0...b.count)
    var cur = [Int](repeating: 0, count: b.count + 1)
    for i in 1...a.count {
        cur[0] = i
        for j in 1...b.count {
            let cost = a[i - 1] == b[j - 1] ? 0 : 1
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
        }
        swap(&prev, &cur)
    }
    return prev[b.count]
}

/// hay i q są już znormalizowane (norm). Każde słowo zapytania musi występować w tekście
/// albo różnić się od któregoś słowa o 1-2 znaki (literówka).
func fuzzyContains(_ hay: String, _ q: String) -> Bool {
    let tokens = q.split(separator: " ").map { String($0) }
    if tokens.isEmpty { return false }
    let words = hay.split(separator: " ").map { String($0) }
    for t in tokens {
        if hay.contains(t) { continue }
        if t.count < 4 { return false }
        let maxD = t.count >= 7 ? 2 : 1
        let tc = Array(t)
        var found = false
        for w in words where abs(w.count - t.count) <= maxD {
            if editDistance(Array(w), tc) <= maxD { found = true; break }
        }
        if !found { return false }
    }
    return true
}


/// Zachowuje właściwe rozszerzenie importowanego pliku audio.
func importedAudioFilename(_ id: String, extension ext: String) -> String? {
    let value = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    let supported = ["mp3", "m4a", "aac", "wav", "aiff", "aif", "caf", "alac"]
    guard supported.contains(value) else { return nil }
    return id + "." + value
}
