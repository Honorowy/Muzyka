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
        let url = fileURL(for: trackID)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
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

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let ns = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let lyric = regex.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyric.isEmpty else { continue }

            for match in matches {
                let minutes = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: match.range(at: 2))) ?? 0
                let fractionText = match.range(at: 3).location == NSNotFound ? "" : ns.substring(with: match.range(at: 3))
                let fraction: Double
                if fractionText.isEmpty {
                    fraction = 0
                } else {
                    fraction = (Double(fractionText) ?? 0) / pow(10, Double(fractionText.count))
                }
                result.append(LyricLine(time: minutes * 60 + seconds + fraction, text: lyric))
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
            Group {
                if lines.isEmpty {
                    ContentUnavailableView {
                        Label("Brak tekstu piosenki", systemImage: "text.quote")
                    } description: {
                        Text("Możesz zaimportować plik tekstowy LRC z czasami kolejnych linijek.")
                    } actions: {
                        Button("Importuj plik LRC") { importing = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brand)
                    }
                } else {
                    LyricsScrollView(lines: lines, time: currentTime)
                }
            }
            .navigationTitle("Tekst piosenki")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text("Tekst piosenki").font(.headline)
                        Text(track.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Importuj / zamień tekst", systemImage: "doc.badge.plus") { importing = true }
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

    @Environment(\.self) private var environment
    private var currentTime: Double {
        // Playback time is supplied through the environment object in LyricsScrollContainer.
        0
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
