import SwiftUI
import UniformTypeIdentifiers

struct LyricLine: Identifiable, Hashable {
    let id = UUID()
    let time: Double
    let text: String
}

enum LyricsStore {
    private static let folder = Dirs.root.appendingPathComponent("Lyrics", isDirectory: true)

    private static func fileURL(for trackID: String) -> URL {
        let name = Data(trackID.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return folder.appendingPathComponent(name + ".lrc")
    }

    static func load(for trackID: String) -> [LyricLine] {
        guard let text = try? String(contentsOf: fileURL(for: trackID), encoding: .utf8) else { return [] }
        return parse(text)
    }

    static func save(_ text: String, for trackID: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try text.write(to: fileURL(for: trackID), atomically: true, encoding: .utf8)
    }

    static func parse(_ text: String) -> [LyricLine] {
        let pattern = "\\[(\\d{1,3}):(\\d{2})(?:[.:](\\d{1,3}))?\\]"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var result: [LyricLine] = []
        var offset = 0.0

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = line.range(of: #"^\[offset:([+-]?\d+)\]$"#, options: [.regularExpression, .caseInsensitive]) {
                let value = String(line[range]).dropFirst(8).dropLast()
                offset = (Double(value) ?? 0) / 1000
                continue
            }
            let ns = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let lyric = regex.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyric.isEmpty else { continue }

            for match in matches {
                let minutes = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: match.range(at: 2))) ?? 0
                guard seconds < 60 else { continue }
                let fractionText = match.range(at: 3).location == NSNotFound ? "" : ns.substring(with: match.range(at: 3))
                let fraction = fractionText.isEmpty ? 0 : (Double(fractionText) ?? 0) / pow(10, Double(fractionText.count))
                result.append(LyricLine(time: max(0, minutes * 60 + seconds + fraction + offset), text: lyric))
            }
        }
        return result.sorted { $0.time < $1.time }
    }
}

struct LyricsView: View {
    @EnvironmentObject var lib: LibraryStore
    let track: Track
    @State private var lines: [LyricLine] = []
    @State private var importing = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            lyricsContent
                .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text("Tekst piosenki").font(.headline)
                        Text(track.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { importing = true } label: {
                            Label("Importuj / zamień tekst", systemImage: "doc.badge.plus")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [.plainText, UTType(filenameExtension: "lrc") ?? .plainText]) { result in
                switch result {
                case .success(let url):
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1250) else {
                            throw CocoaError(.fileReadInapplicableStringEncoding)
                        }
                        let parsed = LyricsStore.parse(text)
                        guard !parsed.isEmpty else {
                            throw NSError(domain: "Muzyka.Lyrics", code: 1,
                                          userInfo: [NSLocalizedDescriptionKey: "Plik nie zawiera poprawnych znaczników czasu LRC."])
                        }
                        try LyricsStore.save(text, for: track.id)
                        lines = parsed
                        lib.flash("Zaimportowano tekst piosenki")
                    } catch {
                        importError = error.localizedDescription
                    }
                case .failure(let error):
                    importError = error.localizedDescription
                }
            }
            .alert("Nie udało się zaimportować tekstu", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button("OK", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .task(id: track.id) {
                lines = LyricsStore.load(for: track.id)
            }
        }
    }

    @ViewBuilder
    private var lyricsContent: some View {
        if lines.isEmpty {
            VStack(spacing: 16) {
                Image(systemName: "text.quote")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text("Brak tekstu piosenki").font(.title3.bold())
                Text("Zaimportuj plik LRC zawierający tekst i czasy kolejnych linijek.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Button { importing = true } label: {
                    Label("Importuj plik LRC", systemImage: "doc.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.brand)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            LyricsScrollView(lines: lines)
        }
    }
}

struct LyricsScrollView: View {
    @EnvironmentObject var player: PlayerStore
    let lines: [LyricLine]

    private var activeIndex: Int {
        lines.lastIndex(where: { $0.time <= player.clock.time }) ?? 0
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 22) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line.text)
                            .font(.system(size: index == activeIndex ? 27 : 21, weight: index == activeIndex ? .bold : .semibold))
                            .foregroundStyle(index == activeIndex ? Color.primary : Color.secondary.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 24)
                            .id(index)
                    }
                }
                .padding(.vertical, 40)
            }
            .onAppear {
                proxy.scrollTo(activeIndex, anchor: .center)
            }
            .onChange(of: activeIndex) { index in
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(index, anchor: .center)
                }
            }
        }
    }
}
