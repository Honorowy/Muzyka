import Foundation
import AVFoundation
import UIKit

struct NamePrompt: Identifiable {
    let id = UUID()
    let title: String
    let initial: String
    let action: (String) -> Void
}

struct ConfirmPrompt: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let button: String
    let action: () -> Void
}

struct DLState {
    var progress: Double
    var text: String
}

struct ArtistGroup: Identifiable {
    let id: String
    let name: String
    let tracks: [Track]
}

struct AlbumGroup: Identifiable {
    let id: String
    let tracks: [Track]
}

private struct RepoSong: Decodable {
    let file: String
    let title: String?
    let artist: String?
    let album: String?
    let dur: Double?
    let cover: String?
    let added: Double?
}

private struct Imported {
    let uid: String
    let file: String
    let info: ID3Info
    let coverFile: String?
    let fallback: String
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var favs: [String] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var sorts: [String: String] = [:]
    @Published var toast: String?
    @Published var dl: DLState?
    @Published var namePrompt: NamePrompt?
    @Published var confirm: ConfirmPrompt?
    @Published var storageText = ""
    @Published var editing: Track?
    @Published private(set) var recent: [String] = []
    @Published var autoFavs: Bool = UserDefaults.standard.bool(forKey: "autoFavs") {
        didSet { UserDefaults.standard.set(autoFavs, forKey: "autoFavs") }
    }
    @Published var autoPlayed: Bool = UserDefaults.standard.bool(forKey: "autoPlayed") {
        didSet { UserDefaults.standard.set(autoPlayed, forKey: "autoPlayed") }
    }
    @Published var fadeOn: Bool = UserDefaults.standard.bool(forKey: "fadeOn") {
        didSet { UserDefaults.standard.set(fadeOn, forKey: "fadeOn") }
    }
    @Published var normalize: Bool = UserDefaults.standard.bool(forKey: "normalize") {
        didSet { UserDefaults.standard.set(normalize, forKey: "normalize") }
    }
    @Published var autoLimitMB: Int = (UserDefaults.standard.object(forKey: "autoLimitMB") as? Int) ?? 2000 {
        didSet { UserDefaults.standard.set(autoLimitMB, forKey: "autoLimitMB") }
    }

    private(set) var byId: [String: Track] = [:]
    var onRemoved: ((String) -> Void)?
    var onUpdated: ((String) -> Void)?

    private var removedSrc: [String] = []
    private var dlTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var storageTask: Task<Void, Never>?
    private var syncing = false
    private var gains: [String: Float] = [:]
    private var analyzing = Set<String>()
    private var silentQueue: [Track] = []
    private var silentRunning = false
    private var downloadingIDs = Set<String>()
    private var pendingDownloadIDs: [String] = Persist.load("pendingDownloads", [String]())
    private let libFile = Dirs.root.appendingPathComponent("library.json")

    init() {
        if let d = try? Data(contentsOf: libFile), let t = try? JSONDecoder().decode([Track].self, from: d) {
            tracks = t
        }
        byId = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        favs = Persist.load("favs", [String]())
        playlists = Persist.load("playlists", [Playlist]())
        sorts = Persist.load("sorts", [String: String]())
        removedSrc = Persist.load("removed", [String]())
        recent = Persist.load("recent", [String]())
        gains = Persist.load("gains", [String: Float]())
        refreshStorage()
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.resumePendingDownloads()
        }
    }

    private func commit() {
        byId = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let d = try? JSONEncoder().encode(tracks) { try? d.write(to: libFile, options: .atomic) }
    }

    // MARK: pliki i adresy

    func localURL(_ t: Track) -> URL? {
        guard let f = t.localFile else { return nil }
        let u = Dirs.audio.appendingPathComponent(f)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    func playURL(_ t: Track) -> URL? {
        if let u = localURL(t) { return u }
        if let p = t.preview { return URL(string: p) }
        if let s = t.src { return Config.remote(s) }
        return nil
    }

    func coverSource(_ t: Track) -> URL? {
        if let f = t.coverFile { return Dirs.covers.appendingPathComponent(f) }
        guard let c = t.cover else { return nil }
        if c.hasPrefix("http") { return URL(string: c) }
        return Config.remote(c)
    }

    func firstCover(_ ts: [Track]) -> URL? {
        for t in ts { if let u = coverSource(t) { return u } }
        return nil
    }

    // MARK: komunikaty

    func flash(_ text: String, _ secs: Double = 1.8) {
        toast = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            if !Task.isCancelled { toast = nil }
        }
    }

    func promptName(_ title: String, initial: String = "", _ action: @escaping (String) -> Void) {
        namePrompt = NamePrompt(title: title, initial: initial, action: action)
    }

    func askRemove(_ t: Track) {
        confirm = ConfirmPrompt(title: "Usunąć „\(t.title)” z biblioteki?", message: "", button: "Usuń",
                                action: { [weak self] in self?.remove(t) })
    }

    // MARK: ulubione i playlisty

    func isFav(_ t: Track) -> Bool { favs.contains(t.id) }

    func toggleFav(_ t: Track) {
        if let i = favs.firstIndex(of: t.id) {
            favs.remove(at: i)
        } else {
            favs.append(t.id)
            if autoFavs { silentDownload(t) }
        }
        Persist.store("favs", favs)
    }

    var allPlaylists: [Playlist] {
        [
            Playlist(id: "fav", name: "Ulubione", items: favs),
            Playlist(id: "smart:recent", name: "Ostatnio odtwarzane", items: recent),
            Playlist(id: "smart:new", name: "Ostatnio dodane", items: newestTracks().map { $0.id })
        ] + playlists
    }

    func playlist(_ id: String) -> Playlist? { allPlaylists.first { $0.id == id } }

    func playlistCover(_ p: Playlist) -> URL? {
        if let file = p.coverFile {
            let url = Dirs.covers.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return firstCover(tracks(in: p))
    }

    func setPlaylistCover(_ pid: String, from source: URL) async {
        guard let index = playlists.firstIndex(where: { $0.id == pid }) else { return }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: source)
            guard let image = UIImage(data: data),
                  let jpg = image.resized(maxSide: 1000).jpegData(compressionQuality: 0.88) else {
                flash("Nie można odczytać obrazu", 3)
                return
            }
            let name = "playlist-" + pid + ".jpg"
            try jpg.write(to: Dirs.covers.appendingPathComponent(name), options: .atomic)
            playlists[index].coverFile = name
            Persist.store("playlists", playlists)
            flash("Zmieniono okładkę playlisty")
        } catch {
            flash("Nie udało się zapisać okładki", 3)
        }
    }

    func removePlaylistCover(_ pid: String) {
        guard let index = playlists.firstIndex(where: { $0.id == pid }) else { return }
        if let file = playlists[index].coverFile {
            try? FileManager.default.removeItem(at: Dirs.covers.appendingPathComponent(file))
        }
        playlists[index].coverFile = nil
        Persist.store("playlists", playlists)
    }

    func tracks(in p: Playlist) -> [Track] { p.items.compactMap { byId[$0] } }

    @discardableResult
    func newPlaylist(_ name: String) -> Playlist {
        let p = Playlist(id: UUID().uuidString, name: name, items: [])
        playlists.append(p)
        Persist.store("playlists", playlists)
        return p
    }

    func toggle(_ t: Track, in pid: String) {
        guard let i = playlists.firstIndex(where: { $0.id == pid }) else { return }
        let name = playlists[i].name
        if let k = playlists[i].items.firstIndex(of: t.id) {
            playlists[i].items.remove(at: k)
            flash("Usunięto z „\(name)”")
        } else {
            playlists[i].items.append(t.id)
            flash("Dodano do „\(name)”")
        }
        Persist.store("playlists", playlists)
    }

    func remove(_ tid: String, from pid: String) {
        if pid == "fav" {
            favs.removeAll { $0 == tid }
            Persist.store("favs", favs)
            return
        }
        guard let i = playlists.firstIndex(where: { $0.id == pid }) else { return }
        playlists[i].items.removeAll { $0 == tid }
        Persist.store("playlists", playlists)
    }

    func rename(_ pid: String, _ name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == pid }) else { return }
        playlists[i].name = name
        Persist.store("playlists", playlists)
    }

    func askDeletePlaylist(_ p: Playlist) {
        confirm = ConfirmPrompt(title: "Usunąć playlistę „\(p.name)”?", message: "", button: "Usuń", action: { [weak self] in
            guard let self else { return }
            self.playlists.removeAll { $0.id == p.id }
            Persist.store("playlists", self.playlists)
        })
    }

    // MARK: sortowanie i grupy

    func setSort(_ tab: String, _ k: SortKey) {
        sorts[tab] = k.rawValue
        Persist.store("sorts", sorts)
    }

    func sortKey(_ tab: String) -> SortKey {
        SortKey(rawValue: sorts[tab] ?? (tab == "playlists" ? "manual" : "title")) ?? .title
    }

    private static func cmp(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: [.caseInsensitive], range: nil, locale: Locale(identifier: "pl"))
    }

    func sorted(_ ts: [Track], tab: String) -> [Track] {
        switch sortKey(tab) {
        case .manual:
            return ts
        case .title:
            return ts.sorted { Self.cmp($0.title, $1.title) == .orderedAscending }
        case .artist:
            return ts.sorted {
                let c = Self.cmp($0.artist, $1.artist)
                if c != .orderedSame { return c == .orderedAscending }
                return Self.cmp($0.title, $1.title) == .orderedAscending
            }
        case .added:
            return ts.sorted {
                if $0.added != $1.added { return $0.added > $1.added }
                if $0.order != $1.order { return $0.order > $1.order }
                return $0.id > $1.id
            }
        }
    }

    func artistGroups() -> [ArtistGroup] {
        var map: [String: (variants: [String: Int], tracks: [Track])] = [:]
        for t in tracks {
            for n in artistNames(t.artist) {
                let k = norm(n)
                var e = map[k] ?? (variants: [:], tracks: [])
                e.variants[n, default: 0] += 1
                e.tracks.append(t)
                map[k] = e
            }
        }
        var out: [ArtistGroup] = []
        for (k, e) in map {
            let name = e.variants.max { $0.value < $1.value }?.key ?? k
            out.append(ArtistGroup(id: k, name: name, tracks: e.tracks))
        }
        let unk = norm(unknownArtist)
        return out.sorted {
            if ($0.id == unk) != ($1.id == unk) { return $1.id == unk }
            return Self.cmp($0.name, $1.name) == .orderedAscending
        }
    }

    func albumGroups() -> [AlbumGroup] {
        let g = Dictionary(grouping: tracks, by: { $0.album })
        return g.map { AlbumGroup(id: $0.key, tracks: $0.value) }
            .sorted { Self.cmp($0.id, $1.id) == .orderedAscending }
    }

    // MARK: usuwanie

    func remove(_ t: Track) {
        if let s = t.src {
            removedSrc.append(s)
            Persist.store("removed", removedSrc)
        }
        if let f = t.localFile { try? FileManager.default.removeItem(at: Dirs.audio.appendingPathComponent(f)) }
        if let c = t.coverFile { try? FileManager.default.removeItem(at: Dirs.covers.appendingPathComponent(c)) }
        tracks.removeAll { $0.id == t.id }
        commit()
        onRemoved?(t.id)
        refreshStorage()
    }

    func setDuration(_ id: String, _ d: Double) {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        tracks[i].duration = d
        commit()
    }

    // MARK: synchronizacja z repozytorium (songs.json)

    func setBase(_ s: String) {
        UserDefaults.standard.set(s.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "baseURL")
        Task { await sync() }
    }

    func sync() async {
        if syncing { return }
        syncing = true
        defer { syncing = false }
        guard let url = Config.remote("songs.json") else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 20
        let data: Data
        do {
            let (d, r) = try await URLSession.shared.data(for: req)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { return }
            data = d
        } catch {
            return
        }
        guard let songs = try? JSONDecoder().decode([RepoSong].self, from: data) else { return }

        var list = tracks
        var changed = false
        let now = Set(songs.map { $0.file })
        let removed = Set(removedSrc)
        let before = list.count
        list.removeAll { t in
            if let s = t.src { return !now.contains(s) && t.localFile == nil }
            return false
        }
        if list.count != before { changed = true }
        var idx: [String: Int] = [:]
        for (i, t) in list.enumerated() { if let s = t.src { idx[s] = i } }

        for (ord, s) in songs.enumerated() {
            let artist = (s.artist == nil || s.artist == "Unknown" || s.artist == "") ? unknownArtist : s.artist!
            if let i = idx[s.file] {
                var t = list[i]
                var u = false
                if t.cover != s.cover { t.cover = s.cover; u = true }
                if t.userEdited != true {
                    if let v = s.title, !v.isEmpty, t.title != v { t.title = v; u = true }
                    if let v = s.album, !v.isEmpty, t.album != v { t.album = v; u = true }
                    if t.artist != artist { t.artist = artist; u = true }
                }
                if let v = s.dur, v > 0, t.duration != v { t.duration = v; u = true }
                if let v = s.added, t.added != v { t.added = v; u = true }
                if t.order != ord { t.order = ord; u = true }
                if u { list[i] = t; changed = true }
            } else if !removed.contains(s.file) {
                let fallback = URL(fileURLWithPath: s.file).deletingPathExtension().lastPathComponent
                list.append(Track(id: "r:" + s.file,
                                  title: (s.title?.isEmpty == false) ? s.title! : fallback,
                                  artist: artist,
                                  album: (s.album?.isEmpty == false) ? s.album! : "Nieznany album",
                                  duration: s.dur ?? 0,
                                  added: s.added ?? 0,
                                  order: ord,
                                  src: s.file,
                                  cover: s.cover))
                changed = true
            }
        }
        if changed {
            tracks = list
            commit()
        }
        if autoFavs {
            for t in tracks where favs.contains(t.id) { silentDownload(t) }
        }
        let urls = tracks.compactMap { coverSource($0) }.filter { !$0.isFileURL }
        if !urls.isEmpty {
            Task.detached(priority: .background) { await ImageCache.shared.prefetch(urls) }
        }
        refreshStorage()
    }

    // MARK: import plików MP3

    func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        var n = 0
        for url in urls {
            n += 1
            toast = "Dodawanie \(n) z \(urls.count)…"
            let access = url.startAccessingSecurityScopedResource()
            let r = await Task.detached(priority: .userInitiated) { Self.importOne(url) }.value
            if access { url.stopAccessingSecurityScopedResource() }
            guard let r else {
                flash("Nieobsługiwany format pliku: " + url.lastPathComponent, 3)
                continue
            }
            let dur = await Self.duration(of: Dirs.audio.appendingPathComponent(r.file))
            let t = Track(id: "i:" + r.uid,
                          title: (r.info.title?.isEmpty == false) ? r.info.title! : r.fallback,
                          artist: (r.info.artist?.isEmpty == false) ? r.info.artist! : unknownArtist,
                          album: (r.info.album?.isEmpty == false) ? r.info.album! : "Nieznany album",
                          duration: dur,
                          added: Date().timeIntervalSince1970,
                          coverFile: r.coverFile,
                          localFile: r.file)
            tracks.append(t)
            commit()
        }
        toast = nil
        refreshStorage()
    }

    nonisolated private static func importOne(_ url: URL) -> Imported? {
        let uid = UUID().uuidString
        guard let file = importedAudioFilename(uid, extension: url.pathExtension) else { return nil }
        let dest = Dirs.audio.appendingPathComponent(file)
        do { try FileManager.default.copyItem(at: url, to: dest) } catch { return nil }
        let info = ID3.read(dest)
        var coverFile: String? = nil
        if let data = info.cover, let img = UIImage(data: data),
           let jpg = img.resized(maxSide: 800).jpegData(compressionQuality: 0.85) {
            let cf = uid + ".jpg"
            if (try? jpg.write(to: Dirs.covers.appendingPathComponent(cf))) != nil { coverFile = cf }
        }
        return Imported(uid: uid, file: file, info: info, coverFile: coverFile,
                        fallback: url.deletingPathExtension().lastPathComponent)
    }

    nonisolated private static func duration(of url: URL) async -> Double {
        let a = AVURLAsset(url: url)
        guard let d = try? await a.load(.duration) else { return 0 }
        let s = CMTimeGetSeconds(d)
        return s.isFinite ? s : 0
    }

    // MARK: tryb offline (pobieranie)

    func toggleOffline(_ t: Track) {
        if t.localFile != nil { removeLocal([t]) } else { startDownloads([t]) }
    }

    func askRemoveDownloads(_ list: [Track]) {
        let xs = list.filter { $0.src != nil && $0.localFile != nil }
        guard !xs.isEmpty else { return }
        confirm = ConfirmPrompt(title: "Usunąć z urządzenia \(nSongs(xs.count))?", message: "Wrócą do strumieniowania.",
                                button: "Usuń", action: { [weak self] in self?.removeLocal(xs) })
    }

    private func removeLocal(_ ts: [Track]) {
        for t in ts {
            if let f = t.localFile { try? FileManager.default.removeItem(at: Dirs.audio.appendingPathComponent(f)) }
            if t.src != nil, let i = tracks.firstIndex(where: { $0.id == t.id }) { tracks[i].localFile = nil }
        }
        commit()
        refreshStorage()
    }

    func startDownloads(_ list: [Track]) {
        if dlTask != nil { flash("Pobieranie już trwa"); return }
        let todo = list.filter { $0.src != nil && $0.localFile == nil && !downloadingIDs.contains($0.id) }
        guard !todo.isEmpty else { return }
        for t in todo {
            downloadingIDs.insert(t.id)
            if !pendingDownloadIDs.contains(t.id) { pendingDownloadIDs.append(t.id) }
        }
        Persist.store("pendingDownloads", pendingDownloadIDs)
        launchDownloads(todo)
    }

    private func resumePendingDownloads() {
        guard dlTask == nil, !pendingDownloadIDs.isEmpty else { return }
        let todo = pendingDownloadIDs.compactMap { byId[$0] }
            .filter { $0.src != nil && $0.localFile == nil && !downloadingIDs.contains($0.id) }
        let valid = Set(todo.map { $0.id })
        pendingDownloadIDs = pendingDownloadIDs.filter { valid.contains($0) }
        Persist.store("pendingDownloads", pendingDownloadIDs)
        guard !todo.isEmpty else { return }
        for t in todo { downloadingIDs.insert(t.id) }
        flash("Wznawiam przerwane pobieranie")
        launchDownloads(todo)
    }

    private func launchDownloads(_ todo: [Track]) {
        dlTask = Task {
            await runDownloads(todo)
            for t in todo { downloadingIDs.remove(t.id) }
            dlTask = nil
        }
    }

    func cancelDownloads() { dlTask?.cancel() }

    private func runDownloads(_ todo: [Track]) async {
        var done = 0, fail = 0
        var full = false, aborted = false
        for (i, t) in todo.enumerated() {
            if Task.isCancelled { aborted = true; break }
            dl = DLState(progress: Double(i) / Double(todo.count), text: "Pobieranie \(i + 1) z \(todo.count): \(t.title)")
            guard let src = t.src, let url = Config.remote(src) else { fail += 1; continue }
            let name = UUID().uuidString + ".mp3"
            let dest = Dirs.audio.appendingPathComponent(name)
            let count = todo.count
            do {
                try await FileDownloader().download(url, to: dest) { p in
                    Task { @MainActor [weak self] in
                        self?.dl?.progress = (Double(i) + p) / Double(count)
                    }
                }
                if let k = tracks.firstIndex(where: { $0.id == t.id }) {
                    tracks[k].localFile = name
                    commit()
                    pendingDownloadIDs.removeAll { $0 == t.id }
                    Persist.store("pendingDownloads", pendingDownloadIDs)
                } else {
                    try? FileManager.default.removeItem(at: dest)
                }
                done += 1
            } catch {
                try? FileManager.default.removeItem(at: dest)
                let ns = error as NSError
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { aborted = true; break }
                fail += 1
                if ns.domain == NSCocoaErrorDomain && ns.code == 640 { full = true; break }
            }
        }
        dl = nil
        if aborted { flash("Anulowano pobieranie") }
        else if full { flash("Brak miejsca na urządzeniu") }
        else if fail > 0 { flash("Pobrano \(done) z \(todo.count), błędy: \(fail)", 3) }
        else { flash("Pobrano \(nSongs(done))") }
        refreshStorage()
    }

    // MARK: historia, ostatnio dodane, edycja

    func noteRecent(_ id: String) {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > 60 { recent.removeLast(recent.count - 60) }
        Persist.store("recent", recent)
    }

    func recentTracks() -> [Track] { recent.compactMap { byId[$0] } }

    func newestTracks() -> [Track] {
        let s = tracks.sorted {
            if $0.added != $1.added { return $0.added > $1.added }
            return $0.order > $1.order
        }
        return Array(s.prefix(50))
    }

    func updateTrack(_ id: String, title: String, artist: String, album: String) {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let al = album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { tracks[i].title = t }
        if !a.isEmpty { tracks[i].artist = a }
        if !al.isEmpty { tracks[i].album = al }
        tracks[i].userEdited = true
        commit()
        onUpdated?(id)
    }

    // MARK: automatyczne pobieranie w tle (ulubione, odtworzone utwory)

    func silentDownload(_ t: Track) {
        guard t.src != nil, t.localFile == nil, !downloadingIDs.contains(t.id) else { return }
        downloadingIDs.insert(t.id)
        silentQueue.append(t)
        if silentRunning { return }
        silentRunning = true
        Task {
            while !silentQueue.isEmpty {
                let t = silentQueue.removeFirst()
                defer { downloadingIDs.remove(t.id) }
                if Self.dirSize(Dirs.audio) > Int64(autoLimitMB) * 1_000_000 {
                    for pending in silentQueue { downloadingIDs.remove(pending.id) }
                    silentQueue.removeAll()
                    break
                }
                guard let i = tracks.firstIndex(where: { $0.id == t.id }), tracks[i].localFile == nil,
                      let src = t.src, let url = Config.remote(src) else { continue }
                let name = UUID().uuidString + ".mp3"
                let dest = Dirs.audio.appendingPathComponent(name)
                do {
                    try await FileDownloader().download(url, to: dest) { _ in }
                    if let k = tracks.firstIndex(where: { $0.id == t.id }) {
                        tracks[k].localFile = name
                        commit()
                    } else {
                        try? FileManager.default.removeItem(at: dest)
                    }
                } catch {
                    try? FileManager.default.removeItem(at: dest)
                }
            }
            silentRunning = false
            refreshStorage()
        }
    }

    // MARK: wyrównanie głośności (dla pobranych plików)

    func gain(for t: Track) -> Float { normalize ? (gains[t.id] ?? 1) : 1 }

    func analyzeLoudness(_ t: Track) {
        guard normalize, gains[t.id] == nil, !analyzing.contains(t.id), let url = localURL(t) else { return }
        analyzing.insert(t.id)
        let id = t.id
        Task {
            let db = await Task.detached(priority: .utility) { Self.loudness(url) }.value
            analyzing.remove(id)
            guard let db else { return }
            // cel: -12 dBFS RMS; tylko ściszamy (maks. do ok. -9 dB)
            let g = Float(min(1.0, pow(10.0, (-12.0 - db) / 20.0)))
            gains[id] = max(g, 0.35)
            Persist.store("gains", gains)
        }
    }

    nonisolated private static func loudness(_ url: URL) -> Double? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let fmt = f.processingFormat
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 32768) else { return nil }
        var sum = 0.0
        var count = 0.0
        while f.framePosition < f.length {
            do { try f.read(into: buf) } catch { break }
            let n = Int(buf.frameLength)
            if n == 0 { break }
            guard let ch = buf.floatChannelData else { return nil }
            for c in 0..<Int(fmt.channelCount) {
                let p = ch[c]
                var s: Float = 0
                for i in 0..<n { s += p[i] * p[i] }
                sum += Double(s)
                count += Double(n)
            }
        }
        guard count > 0 else { return nil }
        let rms = (sum / count).squareRoot()
        return rms > 0 ? 20 * log10(rms) : nil
    }

    // MARK: kopia zapasowa

    func makeBackup() -> URL? {
        let edits = tracks.filter { $0.userEdited == true }
            .map { TrackEdit(id: $0.id, title: $0.title, artist: $0.artist, album: $0.album) }
        let b = Backup(version: 1, favs: favs, playlists: playlists, sorts: sorts,
                       removed: removedSrc, edits: edits, recent: recent)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(b) else { return nil }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("Muzyka-kopia.json")
        do { try d.write(to: f, options: .atomic) } catch { return nil }
        return f
    }

    func restoreBackup(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url), let b = try? JSONDecoder().decode(Backup.self, from: d) else {
            flash("To nie jest prawidłowy plik kopii", 3)
            return
        }
        favs = b.favs
        playlists = b.playlists
        sorts = b.sorts
        removedSrc = b.removed
        recent = b.recent
        for e in b.edits {
            if let i = tracks.firstIndex(where: { $0.id == e.id }) {
                tracks[i].title = e.title
                tracks[i].artist = e.artist
                tracks[i].album = e.album
                tracks[i].userEdited = true
            }
        }
        Persist.store("favs", favs)
        Persist.store("playlists", playlists)
        Persist.store("sorts", sorts)
        Persist.store("removed", removedSrc)
        Persist.store("recent", recent)
        commit()
        flash("Przywrócono kopię zapasową")
    }

    // MARK: miejsce na dysku

    func refreshStorage() {
        let repo = tracks.filter { $0.src != nil }
        let n = repo.filter { $0.localFile != nil }.count
        let total = repo.count
        storageTask?.cancel()
        storageTask = Task {
            let size = await Task.detached(priority: .utility) {
                Self.dirSize(Dirs.audio) + Self.dirSize(Dirs.covers)
            }.value
            guard !Task.isCancelled else { return }
            var parts: [String] = []
            if total > 0 { parts.append("Offline: \(n) z \(total)") }
            parts.append("zajęte " + mbText(size))
            storageText = parts.joined(separator: " · ")
        }
    }

    nonisolated private static func dirSize(_ u: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var s: Int64 = 0
        for case let f as URL in e {
            let v = (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            s += Int64(v)
        }
        return s
    }
}
