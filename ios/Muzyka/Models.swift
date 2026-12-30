import Foundation

struct Track: Identifiable, Codable, Hashable {
    var id: String              // "r:<ścieżka>" (z repo), "i:<uuid>" (import), "p:<id>" (podgląd iTunes)
    var title: String
    var artist: String
    var album: String
    var duration: Double = 0
    var added: Double = 0
    var order: Int = 0
    var src: String? = nil      // ścieżka względna na stronie (utwory z repo)
    var cover: String? = nil    // ścieżka względna na stronie albo pełny URL
    var coverFile: String? = nil // okładka z ID3 zapisana lokalnie
    var localFile: String? = nil // pobrany plik audio (tryb offline)
    var preview: String? = nil  // URL podglądu z iTunes (nie zapisuje się w bibliotece)
    var userEdited: Bool? = nil // dane poprawione ręcznie w aplikacji - synchronizacja ich nie nadpisuje
}

struct TrackEdit: Codable {
    var id: String
    var title: String
    var artist: String
    var album: String
}

/// Kopia zapasowa: ulubione, playlisty, ręczne poprawki, sortowanie, historia.
struct Backup: Codable {
    var version = 1
    var favs: [String]
    var playlists: [Playlist]
    var sorts: [String: String]
    var removed: [String]
    var edits: [TrackEdit]
    var recent: [String]
}

struct Playlist: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var items: [String]
    var coverFile: String? = nil
    var isSmart: Bool { id.hasPrefix("smart:") }
}

enum SortKey: String, CaseIterable {
    case title, artist, added, manual
    var label: String {
        switch self {
        case .title: return "Tytuł"
        case .artist: return "Wykonawca"
        case .added: return "Ostatnio dodane"
        case .manual: return "Kolejność na liście"
        }
    }
}

enum Route: Hashable {
    case artist(String)
    case album(String)
    case playlist(String)
}

struct ITunesResponse: Decodable { let results: [ITunesSong] }

struct ITunesSong: Decodable, Identifiable {
    let trackId: Int
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let trackTimeMillis: Double?
    let artworkUrl100: String?
    let previewUrl: String?
    var id: Int { trackId }
    var cover: String? { artworkUrl100?.replacingOccurrences(of: "100x100bb", with: "300x300bb") }
}

enum ITunes {
    static func search(_ q: String) async -> [ITunesSong] {
        guard var c = URLComponents(string: "https://itunes.apple.com/search") else { return [] }
        c.queryItems = [
            URLQueryItem(name: "term", value: q),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "15"),
            URLQueryItem(name: "country", value: "PL")
        ]
        guard let url = c.url else { return [] }
        do {
            let (d, _) = try await URLSession.shared.data(from: url)
            return try JSONDecoder().decode(ITunesResponse.self, from: d).results
        } catch {
            return []
        }
    }
}
