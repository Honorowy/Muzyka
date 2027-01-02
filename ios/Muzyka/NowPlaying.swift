import SwiftUI
import AVKit

struct NowPlayingView: View {
    @EnvironmentObject var lib: LibraryStore
    @EnvironmentObject var player: PlayerStore
    @State private var showLyrics = false
    @State private var showEqualizer = false

    var body: some View {
        ZStack {
            background
            if let t = player.current {
                VStack(spacing: 14) {
                    if player.showQueue {
                        QueueView()
                    } else {
                        Spacer(minLength: 0)
                        CoverView(url: lib.coverSource(t), corner: 18)
                            .frame(maxWidth: 340, maxHeight: 340)
                            .shadow(color: .black.opacity(0.28), radius: 28, y: 14)
                            .padding(.horizontal, 4)
                            .transition(.opacity.combined(with: .scale(scale: 0.97)))
                        Spacer(minLength: 0)
                        meta(t)
                    }
                    SeekBar(clock: player.clock)
                    controls
                    extras
                    HStack(spacing: 12) {
                        SystemVolume().frame(height: 34)
                        AirPlayRoutePicker().frame(width: 44, height: 34)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 28)
                .padding(.bottom, 12)
                .frame(maxWidth: 420)
                .animation(.easeInOut(duration: 0.3), value: player.showQueue)
            }
        }
        .sheet(isPresented: $showEqualizer) {
            EqualizerView()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showLyrics) {
            if let track = player.current {
                LyricsView(track: track)
            }
        }
    }

    private var background: some View {
        ZStack {
            Color(.systemBackground)
            if let c = player.tint {
                LinearGradient(colors: [Color(uiColor: c).opacity(0.58), Color(uiColor: c).opacity(0.02)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            LinearGradient(colors: [Color.brand.opacity(0.06), .clear],
                           startPoint: .bottomLeading, endPoint: .topTrailing)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.45), value: player.current?.id)
    }

    private func meta(_ t: Track) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t.title)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                Text(t.artist)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if t.preview == nil {
                let fav = lib.isFav(t)
                Button { lib.toggleFav(t) } label: {
                    Image(systemName: fav ? "heart.fill" : "heart")
                        .font(.title3)
                        .foregroundStyle(fav ? Color.brand : Color.secondary)
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel(fav ? "Usuń z ulubionych" : "Dodaj do ulubionych")
            }
        }
    }

    private var controls: some View {
        HStack {
            Button { player.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.title3)
                    .foregroundStyle(player.shuffle ? Color.brand : Color.primary)
                    .frame(width: 48, height: 48)
            }
            .accessibilityLabel("Losowo: " + (player.shuffle ? "włączone" : "wyłączone"))
            Spacer()
            Button { player.prev() } label: {
                Image(systemName: "backward.fill").font(.title).frame(width: 56, height: 56)
            }
            .accessibilityLabel("Poprzedni utwór")
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 76, height: 76)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel(player.isPlaying ? "Pauza" : "Odtwórz")
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.title).frame(width: 56, height: 56)
            }
            .accessibilityLabel("Następny utwór")
            Spacer()
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode == 2 ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(player.repeatMode > 0 ? Color.brand : Color.primary)
                    .frame(width: 48, height: 48)
            }
            .accessibilityLabel("Powtarzanie: " + ["wyłączone", "wszystkie utwory", "jeden utwór"][player.repeatMode])
        }
        .foregroundStyle(Color.primary)
    }

    private var extras: some View {
        HStack {
            Button { player.cycleRate() } label: {
                Text(String(format: "%g×", player.rate))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(player.rate == 1 ? Color.secondary : Color.brand)
                    .frame(minWidth: 44, minHeight: 40)
            }
            .accessibilityLabel("Prędkość odtwarzania")
            Button { showEqualizer = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.title3)
                    .foregroundStyle(player.equalizerEnabled ? Color.brand : Color.secondary)
                    .frame(width: 44, height: 40)
            }
            .accessibilityLabel("Equalizer")
            Spacer()
            Button { showLyrics = true } label: {
                Image(systemName: "quote.opening")
                    .font(.title3)
                    .foregroundStyle(Color.secondary)
                    .frame(width: 44, height: 40)
            }
            .accessibilityLabel("Tekst piosenki")
            Spacer()
            Menu {
                ForEach([15, 30, 45, 60], id: \.self) { m in
                    Button("\(m) minut") { player.setSleep(minutes: m) }
                }
                Button("Po zakończeniu utworu") { player.sleepAfterTrack() }
                if player.sleepEnd != nil || player.sleepAtEnd {
                    Button("Wyłącz timer", role: .destructive) { player.setSleep(minutes: nil) }
                }
            } label: {
                Image(systemName: "moon.zzz.fill")
                    .foregroundStyle((player.sleepEnd != nil || player.sleepAtEnd) ? Color.brand : Color.secondary)
                    .frame(width: 44, height: 40)
            }
            Spacer()
            Button { player.showQueue.toggle() } label: {
                Image(systemName: "list.bullet")
                    .foregroundStyle(player.showQueue ? Color.brand : Color.secondary)
                    .frame(width: 44, height: 40)
            }
            .accessibilityLabel("Kolejka")
        }
    }
}

struct SeekBar: View {
    @ObservedObject var clock: PlaybackClock
    @EnvironmentObject var player: PlayerStore
    @State private var dragging = false
    @State private var value = 0.0

    var body: some View {
        let shown = dragging ? value : clock.time
        VStack(spacing: 2) {
            Slider(value: Binding(get: { dragging ? value : clock.time }, set: { value = $0 }),
                   in: 0...max(clock.duration, 1)) { editing in
                if editing {
                    dragging = true
                    value = clock.time
                } else {
                    player.seek(to: value)
                    dragging = false
                }
            }
            HStack {
                Text(fmt(shown))
                Spacer()
                Text("-" + fmt(max(0, clock.duration - shown)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

struct QueueView: View {
    @EnvironmentObject var lib: LibraryStore
    @EnvironmentObject var player: PlayerStore

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text("Dalej").font(.title3.bold())
                Spacer()
                Button("Wyczyść kolejkę") { player.clearAfterCurrent() }
                    .disabled(player.qi + 1 >= player.queue.count)
            }
            List {
                ForEach(Array(player.queue.enumerated()), id: \.offset) { j, id in
                    if let t = lib.byId[id] { row(j, t) }
                }
                .onMove { src, dst in
                    if let a = src.first { player.moveQueue(from: a, to: dst > a ? dst - 1 : dst) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
        }
    }

    private func row(_ j: Int, _ t: Track) -> some View {
        HStack(spacing: 12) {
            Button { player.go(j) } label: {
                HStack(spacing: 12) {
                    CoverView(url: lib.coverSource(t)).frame(width: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).fontWeight(.medium)
                            .foregroundStyle(j == player.qi ? Color.brand : Color.primary).lineLimit(1)
                        Text(t.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if j != player.qi {
                Button { player.removeFromQueue(j) } label: {
                    Image(systemName: "xmark").foregroundStyle(.secondary).frame(width: 32, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Usuń z kolejki: " + t.title)
            }
        }
        .opacity(j < player.qi ? 0.5 : 1)
        .deleteDisabled(true)
    }
}


struct AirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView(frame: .zero)
        view.tintColor = .secondaryLabel
        view.activeTintColor = UIColor(Color.brand)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}


struct EqualizerView: View {
    @EnvironmentObject var player: PlayerStore
    @State private var selectedPreset = "Własny"

    private let presets: [(String, [Float])] = [
        ("Płaski", [0, 0, 0, 0, 0]),
        ("Bass Boost", [6, 4, 0, 0, 1]),
        ("Pop", [-1, 2, 4, 2, -1]),
        ("Rock", [4, 2, -1, 3, 5]),
        ("Hip-Hop", [5, 4, 1, 2, 3]),
        ("Klasyczna", [3, 2, 0, 2, 3]),
        ("Wokal", [-2, 0, 4, 5, 2])
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Toggle("Włącz equalizer", isOn: Binding(
                    get: { player.equalizerEnabled },
                    set: { player.setEqualizerEnabled($0) }
                ))
                .tint(Color.brand)

                HStack(spacing: 0) {
                    ForEach(Array(EqualizerProcessor.bands.enumerated()), id: \.offset) { index, band in
                        VStack(spacing: 10) {
                            Text(String(format: "%+.0f", player.equalizerGains.indices.contains(index) ? player.equalizerGains[index] : 0))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Slider(value: Binding(
                                get: { Double(player.equalizerGains.indices.contains(index) ? player.equalizerGains[index] : 0) },
                                set: { player.setEqualizerBand(index, gain: Float($0)); selectedPreset = "Własny" }
                            ), in: -12...12)
                            .rotationEffect(.degrees(-90))
                            .frame(width: 105, height: 30)
                            .disabled(!player.equalizerEnabled)
                            Text(band.name)
                                .font(.caption2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 145)

                HStack {
                    Text("−12 dB")
                    Spacer()
                    Text("0 dB")
                    Spacer()
                    Text("+12 dB")
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)

                HStack {
                    Menu {
                        ForEach(presets, id: \.0) { preset in
                            Button(preset.0) {
                                selectedPreset = preset.0
                                player.setEqualizerPreset(preset.1)
                            }
                        }
                    } label: {
                        Label(selectedPreset, systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                    Button("Resetuj") {
                        selectedPreset = "Płaski"
                        player.resetEqualizer()
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
            .padding(22)
            .navigationTitle("Equalizer")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear {
            if let preset = presets.first(where: { $0.1 == player.equalizerGains }) {
                selectedPreset = preset.0
            } else {
                selectedPreset = "Własny"
            }
        }
    }
}
