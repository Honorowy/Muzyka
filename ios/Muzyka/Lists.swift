import SwiftUI
import UniformTypeIdentifiers

// MARK: - Utwory

struct SongsTab: View {
    @EnvironmentObject var lib: LibraryStore
    @State private var importing = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            TrackList(tracks: lib.sorted(lib.tracks, tab: "songs"), tab: "songs",
                      emptyText: "Biblioteka jest pusta.\nDotknij + i wybierz pliki MP3.")
                .navigationTitle("Utwory")
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            Button { importing = true } label: { Label("Dodaj pliki MP3", systemImage: "plus") }
                            Button { showSettings = true } label: { Label("Adres strony", systemImage: "gearshape") }
                        } label: {
                            Image(systemName: "plus.circle")
                        }
                    }
                }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.mp3, .audio], allowsMultipleSelection: true) { result in
                    if case .success(let urls) = result { Task { await lib.importFiles(urls) } }
                }
                .sheet(isPresented: $showSettings) { SettingsView() }
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .miniPlayer()
    }
}

struct SettingsView: View {
    @EnvironmentObject var lib: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("Adres strony z muzyką"),
                        footer: Text("Stąd aplikacja pobiera songs.json, utwory i okładki (GitHub Pages).")) {
                    TextField("https://…", text: $text)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Button("Przywróć domyślny") { text = Config.defaultBase }
                }
            }
            .navigationTitle("Ustawienia")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Anuluj") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Zapisz") { lib.setBase(text); dismiss() }
                }
            }
            .onAppear { text = Config.base.absoluteString }
        }
    }
}

// MARK: - lista utworów (używana wszędzie)

struct TrackList: View {
    let tracks: [Track]
    let tab: String
    var playlist: Playlist? = nil
    var emptyText = ""

    var body: some View {
        List {
            if tracks.isEmpty {
                Text(emptyText)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                    .listRowSeparator(.hidden)
            } else {
                ActionBar(tracks: tracks, tab: tab)
                    .listRowSeparator(.hidden)
                ForEach(tracks) { t in
                    TrackRow(track: t, list: tracks, playlist: playlist)
                }
            }
        }
        .listStyle(.plain)
    }
}

struct ActionBar: View {
    @EnvironmentObject var lib: LibraryStore
    @EnvironmentObject var player: PlayerStore
    let tracks: [Track]
    let tab: String

    private func pill(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .foregroundStyle(Color.brand)
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        let todo = tracks.filter { $0.src != nil && $0.localFile == nil }.count
        let have = tracks.filter { $0.src != nil && $0.localFile != nil }.count
        let dur = tracks.reduce(0.0) { $0 + $1.duration }
        let cur = lib.sortKey(tab)
        let keys: [SortKey] = tab == "playlists" ? SortKey.allCases : SortKey.allCases.filter { $0 != .manual }

        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    pill("Odtwórz", "play.fill") { player.start(tracks.map { $0.id }, at: 0, shuffle: false) }
                    pill("Losowo", "shuffle") {
                        player.start(tracks.map { $0.id }, at: Int.random(in: 0..<tracks.count), shuffle: true)
                    }
                    if todo > 0 {
                        pill("Pobierz (\(todo))", "arrow.down.circle") { lib.startDownloads(tracks) }
                    }
                    if have > 0 {
                        pill("Pobrane (\(have))", "checkmark.circle") { lib.askRemoveDownloads(tracks) }
                    }
                    Menu {
                        ForEach(keys, id: \.self) { k in
                            Button { lib.setSort(tab, k) } label: {
                                if cur == k { Label(k.label, systemImage: "checkmark") } else { Text(k.label) }
                            }
                        }
                    } label: {
                        Label(cur.label, systemImage: "arrow.up.arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(Color.brand)
                    }
                }
            }
            Text(nSongs(tracks.count) + (dur > 0 ? " · " + tot(dur) : ""))
                .font(.footnote).foregroundStyle(.secondary)
            if !lib.storageText.isEmpty {
                Text(lib.storageText).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct TrackRow: View {
    @EnvironmentObject var lib: LibraryStore
    @EnvironmentObject var player: PlayerStore
    let track: Track
    let list: [Track]
    var playlist: Playlist? = nil

    var body: some View {
        let on = player.current?.id == track.id
        let fav = lib.isFav(track)
        HStack(spacing: 8) {
            Button {
                player.start(list.map { $0.id }, at: list.firstIndex(where: { $0.id == track.id }) ?? 0)
            } label: {
                HStack(spacing: 14) {
                    CoverView(url: lib.coverSource(track)).frame(width: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).fontWeight(.medium)
                            .foregroundStyle(on ? Color.brand : Color.primary).lineLimit(1)
                        Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if track.duration > 0 {
                Text(fmt(track.duration)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            if track.src != nil {
                Button { lib.toggleOffline(track) } label: {
                    Image(systemName: track.localFile != nil ? "checkmark.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(track.localFile != nil ? Color.brand : Color.secondary)
                        .frame(width: 30, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(track.localFile != nil ? "Usuń pobrany plik" : "Pobierz do trybu offline")
            }
            Button { lib.toggleFav(track) } label: {
                Image(systemName: fav ? "heart.fill" : "heart")
                    .foregroundStyle(fav ? Color.brand : Color.secondary)
                    .frame(width: 30, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(fav ? "Usuń z ulubionych" : "Dodaj do ulubionych")

            Menu { TrackMenu(track: track, playlist: playlist) } label: {
                Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 30, height: 36)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button { player.enqueue(track, next: true) } label: { Label("Dalej", systemImage: "text.insert") }
                .tint(Color.brand)
        }
        .contextMenu { TrackMenu(track: track, playlist: playlist) }
    }
}

struct TrackMenu: View {
    @EnvironmentObject var lib: LibraryStore
    @EnvironmentObject var player: PlayerStore
    let track: Track
    var playlist: Playlist? = nil

    var body: some View {
        Button { player.enqueue(track, next: true) } label: { Label("Odtwórz następne", systemImage: "text.insert") }
        Button { player.enqueue(track, next: false) } label: { Label("Dodaj do kolejki", systemImage: "text.append") }
        Menu {
            ForEach(lib.playlists) { p in
                Button { lib.toggle(track, in: p.id) } label: {
                    if p.items.contains(track.id) { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                }
            }
            Button {
                lib.promptName("Nowa playlista") { name in
                    let p = lib.newPlaylist(name)
                    lib.toggle(track, in: p.id)
                }
            } label: { Label("Nowa playlista…", systemImage: "plus") }
        } label: { Label("Dodaj do playlisty", systemImage: "music.note.list") }
        Button { lib.toggleFav(track) } label: {
            Label(lib.isFav(track) ? "Usuń z ulubionych" : "Dodaj do ulubionych", systemImage: lib.isFav(track) ? "heart.slash" : "heart")
        }
        if let p = playlist {
            Button(role: .destructive) { lib.remove(track.id, from: p.id) } label: {
                Label("Usuń z playlisty „\(p.name)”", systemImage: "minus.circle")
            }
        }
        Button(role: .destructive) { lib.askRemove(track) } label: { Label("Usuń z biblioteki", systemImage: "trash") }
    }
}

// MARK: - Wykonawcy

struct ArtistsTab: View {
    @EnvironmentObject var lib: LibraryStore

    var body: some View {
        NavigationStack {
            let groups = lib.artistGroups()
            Group {
                if groups.isEmpty {
                    Text("Biblioteka jest pusta.").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 24) {
                            ForEach(groups) { g in
                                NavigationLink(value: Route.artist(g.id)) {
                                    VStack(spacing: 6) {
                                        CoverView(url: lib.firstCover(g.tracks), circle: true)
                                        Text(g.name).fontWeight(.medium).lineLimit(1)
                                        Text(nSongs(g.tracks.count)).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Wykonawcy")
            .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .miniPlayer()
    }
}

// MARK: - Albumy

struct AlbumsTab: View {
    @EnvironmentObject var lib: LibraryStore

    var body: some View {
        NavigationStack {
            let groups = lib.albumGroups()
            Group {
                if groups.isEmpty {
                    Text("Biblioteka jest pusta.").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 24) {
                            ForEach(groups) { g in
                                NavigationLink(value: Route.album(g.id)) {
                                    VStack(spacing: 6) {
                                        CoverView(url: lib.firstCover(g.tracks), corner: 10)
                                        Text(g.id).fontWeight(.medium).lineLimit(1)
                                        Text(g.tracks.first?.artist ?? "").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Albumy")
            .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .miniPlayer()
    }
}

// MARK: - Playlisty

struct PlaylistsTab: View {
    @EnvironmentObject var lib: LibraryStore

    var body: some View {
        NavigationStack {
            List {
                ForEach(lib.allPlaylists) { p in
                    let ts = lib.tracks(in: p)
                    NavigationLink(value: Route.playlist(p.id)) {
                        HStack(spacing: 14) {
                            if p.id == "fav" {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(.secondarySystemFill))
                                    Image(systemName: "heart.fill").foregroundStyle(Color.brand)
                                }
                                .frame(width: 52, height: 52)
                            } else {
                                CoverView(url: lib.firstCover(ts)).frame(width: 52)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).fontWeight(.medium).lineLimit(1)
                                Text(nSongs(ts.count)).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions {
                        if p.id != "fav" {
                            Button(role: .destructive) { lib.askDeletePlaylist(p) } label: { Label("Usuń", systemImage: "trash") }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Playlisty")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Nowa") { lib.promptName("Nowa playlista") { _ = lib.newPlaylist($0) } }
                }
            }
            .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .miniPlayer()
    }
}

// MARK: - widoki szczegółowe

struct RouteView: View {
    let route: Route

    var body: some View {
        switch route {
        case .artist(let k): ArtistDetail(key: k)
        case .album(let n): AlbumDetail(name: n)
        case .playlist(let id): PlaylistDetail(pid: id)
        }
    }
}

struct ArtistDetail: View {
    @EnvironmentObject var lib: LibraryStore
    let key: String

    var body: some View {
        if let g = lib.artistGroups().first(where: { $0.id == key }) {
            TrackList(tracks: lib.sorted(g.tracks, tab: "artists"), tab: "artists")
                .navigationTitle(g.name)
                .navigationBarTitleDisplayMode(.inline)
        } else {
            EmptyView()
        }
    }
}

struct AlbumDetail: View {
    @EnvironmentObject var lib: LibraryStore
    let name: String

    var body: some View {
        let ts = lib.tracks.filter { $0.album == name }
        if ts.isEmpty {
            EmptyView()
        } else {
            TrackList(tracks: lib.sorted(ts, tab: "albums"), tab: "albums")
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct PlaylistDetail: View {
    @EnvironmentObject var lib: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let pid: String

    var body: some View {
        if let p = lib.playlist(pid) {
            TrackList(tracks: lib.sorted(lib.tracks(in: p), tab: "playlists"), tab: "playlists", playlist: p,
                      emptyText: pid == "fav" ? "Brak ulubionych.\nDotknij ♡ przy utworze." : "Playlista jest pusta.\nDodaj utwory z menu ···.")
                .navigationTitle(p.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        if pid != "fav" {
                            Menu {
                                Button { lib.promptName("Zmień nazwę", initial: p.name) { lib.rename(pid, $0) } } label: {
                                    Label("Zmień nazwę", systemImage: "pencil")
                                }
                                Button(role: .destructive) { lib.askDeletePlaylist(p) } label: {
                                    Label("Usuń playlistę", systemImage: "trash")
                                }
                            } label: { Image(systemName: "ellipsis.circle") }
                        }
                    }
                }
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }
}

// MARK: - Szukaj (biblioteka + podglądy z iTunes)

struct SearchTab: View {
    @EnvironmentObject var lib: LibraryStore
    @EnvironmentObject var player: PlayerStore
    @State private var q = ""
    @State private var remote: [ITunesSong] = []
    @State private var loading = false

    var body: some View {
        NavigationStack {
            let s = norm(q.trimmingCharacters(in: .whitespaces))
            let local = s.isEmpty ? [] : lib.tracks.filter { norm($0.title + " " + $0.artist + " " + $0.album).contains(s) }
            List {
                if s.isEmpty {
                    Text("Wpisz tytuł utworu lub wykonawcę, aby wyszukać w bibliotece i w internecie.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                        .listRowSeparator(.hidden)
                } else {
                    Section("Lokalne w bibliotece") {
                        if local.isEmpty {
                            Text("Brak lokalnych wyników.").foregroundStyle(.secondary)
                        } else {
                            ForEach(local) { t in TrackRow(track: t, list: local) }
                        }
                    }
                    Section("Wyniki z iTunes / sieci") {
                        if loading {
                            HStack(spacing: 8) { ProgressView(); Text("Szukam w internecie…").foregroundStyle(.secondary) }
                        } else if remote.isEmpty {
                            Text(q.trimmingCharacters(in: .whitespaces).count >= 2 ? "Brak wyników z sieci." : "Wpisz co najmniej 2 znaki.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(remote) { r in
                                Button { player.playPreview(r) } label: {
                                    HStack(spacing: 14) {
                                        CoverView(url: r.cover.flatMap { URL(string: $0) }).frame(width: 52)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(r.trackName ?? "Utwór").fontWeight(.medium).lineLimit(1)
                                            Text((r.artistName ?? "") + ((r.trackTimeMillis ?? 0) > 0 ? " · " + fmt((r.trackTimeMillis ?? 0) / 1000) : ""))
                                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                        Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(Color.brand)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Szukaj")
            .searchable(text: $q, prompt: "Utwory, wykonawcy, albumy")
            .task(id: q) {
                let t = q.trimmingCharacters(in: .whitespaces)
                guard t.count >= 2 else { remote = []; loading = false; return }
                loading = true
                try? await Task.sleep(nanoseconds: 350_000_000)
                if Task.isCancelled { return }
                let r = await ITunes.search(t)
                if Task.isCancelled { return }
                remote = r
                loading = false
            }
            .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .miniPlayer()
    }
}
