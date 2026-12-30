import SwiftUI
import MediaPlayer

struct ContentView: View {
    @EnvironmentObject var lib: LibraryStore
    @EnvironmentObject var player: PlayerStore
    @Environment(\.scenePhase) private var phase
    @State private var nameDraft = ""

    private var nameBinding: Binding<Bool> {
        Binding(get: { lib.namePrompt != nil }, set: { if !$0 { lib.namePrompt = nil } })
    }
    private var confirmBinding: Binding<Bool> {
        Binding(get: { lib.confirm != nil }, set: { if !$0 { lib.confirm = nil } })
    }

    var body: some View {
        TabView {
            SongsTab().tabItem { Label("Utwory", systemImage: "music.note") }
            ArtistsTab().tabItem { Label("Wykonawcy", systemImage: "music.mic") }
            AlbumsTab().tabItem { Label("Albumy", systemImage: "square.stack") }
            PlaylistsTab().tabItem { Label("Playlisty", systemImage: "music.note.list") }
            SearchTab().tabItem { Label("Szukaj", systemImage: "magnifyingglass") }
        }
        .sheet(isPresented: $player.showNowPlaying) {
            NowPlayingView()
                .presentationDragIndicator(.visible)
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let d = lib.dl { DownloadBanner(state: d) }
                if let t = lib.toast {
                    Text(t)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .padding(.top, 8)
            .padding(.horizontal)
            .animation(.default, value: lib.toast)
        }
        .alert(lib.namePrompt?.title ?? "", isPresented: nameBinding, presenting: lib.namePrompt) { p in
            TextField("Nazwa", text: $nameDraft)
            Button("Zapisz") {
                let n = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !n.isEmpty { p.action(n) }
            }
            Button("Anuluj", role: .cancel) {}
        }
        .onChange(of: lib.namePrompt?.id) { _ in
            nameDraft = lib.namePrompt?.initial ?? ""
        }
        .confirmationDialog(lib.confirm?.title ?? "", isPresented: confirmBinding, titleVisibility: .visible, presenting: lib.confirm) { c in
            Button(c.button, role: .destructive) { c.action() }
            Button("Anuluj", role: .cancel) {}
        } message: { c in
            if !c.message.isEmpty { Text(c.message) }
        }
        .background(Color.clear.sheet(item: $lib.editing) { EditTrackView(track: $0) })
        .task {
            if let n = Expiry.daysLeft(), n <= 2 {
                lib.flash("Podpis aplikacji wygasa za \(max(n, 0)) dni. Odnów go w Sideloadly.", 6)
            }
            if UserDefaults.standard.bool(forKey: "expiryReminder") { Expiry.scheduleReminder { _ in } }
            await lib.sync()
        }
        .onChange(of: phase) { p in
            if p == .active { Task { await lib.sync() } }
        }
    }
}

struct DownloadBanner: View {
    @EnvironmentObject var lib: LibraryStore
    let state: DLState

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(state.text).font(.subheadline).lineLimit(1)
                Spacer()
                Button("Anuluj") { lib.cancelDownloads() }
                    .font(.subheadline.weight(.semibold))
            }
            ProgressView(value: state.progress)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: 420)
    }
}

// MARK: - mini odtwarzacz nad paskiem zakładek

struct MiniPlayer: View {
    @EnvironmentObject var lib: LibraryStore
    @EnvironmentObject var player: PlayerStore

    var body: some View {
        if let t = player.current {
            let progress = player.clock.duration > 0
                ? min(max(player.clock.time / player.clock.duration, 0), 1)
                : 0
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button { player.showNowPlaying = true } label: {
                        HStack(spacing: 12) {
                            CoverView(url: lib.coverSource(t)).frame(width: 44)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(t.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(t.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Otwórz odtwarzacz")

                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3.weight(.semibold))
                            .frame(width: 40, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "Pauza" : "Odtwórz")

                    Button { player.next() } label: {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                            .frame(width: 36, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Następny utwór")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.16))
                        Capsule().fill(Color.brand)
                            .frame(width: geometry.size.width * progress)
                    }
                }
                .frame(height: 2)
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
            }
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
        }
    }
}

struct MiniInset: ViewModifier {
    @EnvironmentObject var player: PlayerStore

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if player.current != nil {
                MiniPlayer()
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
        }
    }
}

extension View {
    func miniPlayer() -> some View { modifier(MiniInset()) }
}

// MARK: - głośność systemowa (suwak jak w Apple Music)

struct SystemVolume: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: .zero)
        v.tintColor = UIColor(Color.brand)
        return v
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
