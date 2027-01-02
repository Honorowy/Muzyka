import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import ActivityKit

struct Prefs: Codable {
    var shuffle = false
    var rep = 0
    var rate = 1.0
}
struct QSave: Codable {
    var q: [String]
    var b: [String]
    var i: Int
}
struct LastPos: Codable {
    var id: String
    var t: Double
}

/// Osobny obiekt na czas odtwarzania, żeby listy nie przerysowywały się co 0,25 s.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var time = 0.0
    @Published var duration = 0.0
}

@MainActor
final class PlayerStore: ObservableObject {
    let lib: LibraryStore
    let clock = PlaybackClock()

    @Published private(set) var current: Track?
    @Published private(set) var queue: [String] = []
    @Published private(set) var qi = -1
    @Published private(set) var isPlaying = false
    @Published var shuffle = false
    @Published var repeatMode = 0      // 0 wyłączone, 1 wszystkie, 2 jeden utwór
    @Published var rate = 1.0
    @Published var sleepEnd: Date?
    @Published var sleepAtEnd = false
    @Published var showNowPlaying = false
    @Published var showQueue = false
    @Published var tint: UIColor?
    @Published var equalizerGains: [Float] = Persist.load("equalizerGains", Array(repeating: 0, count: 5))
    @Published var equalizerEnabled = UserDefaults.standard.bool(forKey: "equalizerEnabled")

    private let equalizerAudio = EqualizerAudio()

    private let player = AVQueuePlayer()
    private var base: [String] = []
    private var timeObs: Any?
    private var statusObs: NSKeyValueObservation?
    private var itemObs: NSKeyValueObservation?
    private var sleepTask: Task<Void, Never>?
    private var lastSave = Date.distantPast
    private var preloaded: (item: AVPlayerItem, index: Int)?
    private var gain: Float = 1
    private var fade: Float = 1
    private var autoTried = Set<String>()
    private var liveActivity: Activity<PlaybackActivityAttributes>?
    private var lastActivitySync = Date.distantPast

    init(lib: LibraryStore) {
        self.lib = lib
        let p = Persist.load("prefs", Prefs())
        shuffle = p.shuffle
        repeatMode = p.rep
        rate = p.rate
        player.defaultRate = Float(rate)
        equalizerAudio.setGains(equalizerEnabled ? equalizerGains : Array(repeating: 0, count: 5))

        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [])
        try? s.setActive(true)

        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            let sec = t.seconds
            Task { @MainActor in self?.tick(sec) }
        }
        statusObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let playing = p.timeControlStatus == .playing
            Task { @MainActor in self?.setPlaying(playing) }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.ended() }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let opts = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in self?.interruption(type, opts) }
        }
        setupRemote()
        lib.onRemoved = { [weak self] id in self?.handleRemoved(id) }
        lib.onUpdated = { [weak self] id in self?.trackUpdated(id) }
        resume()
    }

    // MARK: sterowanie

    func play() {
        guard let c = current else { return }
        if player.currentItem == nil { load(c, hold: false, at: 0); return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if clock.duration > 0, clock.time >= clock.duration - 0.3 { seek(to: 0) }
        player.defaultRate = Float(rate)
        player.play()
    }

    func pause() { player.pause() }

    func toggle() { isPlaying ? pause() : play() }

    func seek(to s: Double) {
        let t = max(0, s)
        if player.currentItem == nil, let c = current {
            load(c, hold: true, at: t)
            return
        }
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600))
        clock.time = t
        updateNowPlaying(full: false)
    }

    func next(auto: Bool = false) {
        guard !queue.isEmpty else { return }
        var i = qi + 1
        if i >= queue.count {
            if auto && repeatMode != 1 { player.pause(); endLiveActivity(); return }
            i = 0
            if shuffle && queue.count > 1 {
                let curId = current?.id
                queue.shuffle()
                if queue[0] == curId {
                    let j = 1 + Int.random(in: 0..<(queue.count - 1))
                    queue.swapAt(0, j)
                }
            }
        }
        go(i)
    }

    func prev() {
        if queue.isEmpty || clock.time > 3 { seek(to: 0); return }
        go((qi - 1 + queue.count) % queue.count)
    }

    func start(_ ids: [String], at i: Int, shuffle sf: Bool? = nil) {
        guard !ids.isEmpty, i >= 0, i < ids.count else { return }
        if let sf, sf != shuffle { shuffle = sf; savePrefs() }
        base = ids
        var idx = i
        if shuffle {
            var rest = ids
            rest.remove(at: i)
            queue = [ids[i]] + rest.shuffled()
            idx = 0
        } else {
            queue = ids
        }
        go(idx)
    }

    func go(_ i: Int, hold: Bool = false, at t0: Double = 0) {
        guard i >= 0, i < queue.count, let t = lib.byId[queue[i]] else { return }
        qi = i
        load(t, hold: hold, at: t0)
        saveQueue()
    }

    func playPreview(_ r: ITunesSong) {
        guard let p = r.previewUrl else {
            lib.flash("Brak dostępnego strumienia dla tego utworu", 3)
            return
        }
        let t = Track(id: "p:\(r.trackId)", title: r.trackName ?? "Utwór", artist: r.artistName ?? unknownArtist,
                      album: r.collectionName ?? "Album", duration: (r.trackTimeMillis ?? 0) / 1000,
                      cover: r.cover, preview: p)
        queue = []; base = []; qi = -1
        lib.flash("Odtwarzanie podglądu audio…")
        load(t, hold: false, at: 0)
    }

    private func makeItem(_ t: Track, _ url: URL) -> AVPlayerItem {
        if t.src != nil, !url.isFileURL {
            // Wydania GitHuba oddają pliki jako application/octet-stream - podpowiadamy typ audio.
            let asset = AVURLAsset(url: url, options: ["AVURLAssetOutOfBandMIMETypeKey": "audio/mpeg"])
            let item = AVPlayerItem(asset: asset)
            Task { await equalizerAudio.apply(to: item) }
            return item
        }
        let item = AVPlayerItem(url: url)
        Task { await equalizerAudio.apply(to: item) }
        return item
    }

    private func observeStatus(_ item: AVPlayerItem) -> NSKeyValueObservation {
        item.observe(\.status, options: [.new]) { [weak self] it, _ in
            if it.status == .failed {
                let msg = it.error?.localizedDescription ?? "nieznany błąd"
                Task { @MainActor in self?.lib.flash("Błąd audio: \(msg)", 5) }
            }
        }
    }

    private func applyVolume() {
        player.volume = max(0, min(1, gain * fade))
    }

    private func load(_ t: Track, hold: Bool, at t0: Double) {
        guard let url = lib.playURL(t) else {
            lib.flash("Brak pliku audio: \(t.title)", 4)
            return
        }
        cancelPreload()
        current = t
        clock.duration = t.duration
        clock.time = t0
        let item = makeItem(t, url)
        itemObs = observeStatus(item)
        player.removeAllItems()
        player.insert(item, after: nil)
        gain = lib.gain(for: t)
        fade = (lib.fadeOn && t0 == 0) ? 0.1 : 1
        applyVolume()
        if t0 > 0 { player.seek(to: CMTime(seconds: t0, preferredTimescale: 600)) }
        if hold { player.pause() } else { play() }
        if t.preview == nil {
            Persist.store("last", LastPos(id: t.id, t: t0))
            if !hold { lib.noteRecent(t.id) }
        }
        updateTint(t)
        updateNowPlaying(full: true)
        syncLiveActivity(force: true)
        lib.analyzeLoudness(t)
    }

    // MARK: wczytywanie następnego utworu z wyprzedzeniem

    private func preloadNext() {
        let i = qi + 1
        guard preloaded == nil, i < queue.count, let t = lib.byId[queue[i]],
              let url = lib.playURL(t), let cur = player.currentItem else { return }
        let item = makeItem(t, url)
        player.insert(item, after: cur)
        preloaded = (item: item, index: i)
    }

    private func cancelPreload() {
        if let p = preloaded { player.remove(p.item) }
        preloaded = nil
    }

    /// Kolejka zadziałała sama (następny utwór już gra) - aktualizujemy tylko stan aplikacji.
    private func adopt(_ t: Track, index: Int, item: AVPlayerItem) {
        qi = index
        current = t
        clock.time = 0
        clock.duration = t.duration
        itemObs = observeStatus(item)
        gain = lib.gain(for: t)
        fade = lib.fadeOn ? 0.1 : 1
        applyVolume()
        saveQueue()
        if t.preview == nil {
            Persist.store("last", LastPos(id: t.id, t: 0))
            lib.noteRecent(t.id)
        }
        updateTint(t)
        updateNowPlaying(full: true)
        syncLiveActivity(force: true)
        lib.analyzeLoudness(t)
    }

    private func ended() {
        guard current != nil else { return }
        if sleepAtEnd {
            sleepAtEnd = false
            cancelPreload()
            lib.flash("Timer: zatrzymano")
            return
        }
        if repeatMode == 2 {
            cancelPreload()
            if let c = current { load(c, hold: false, at: 0) }
            return
        }
        if let p = preloaded {
            preloaded = nil
            if player.currentItem === p.item, p.index < queue.count, let t = lib.byId[queue[p.index]] {
                adopt(t, index: p.index, item: p.item)
                return
            }
        }
        next(auto: true)
    }

    // MARK: kolejka

    func enqueue(_ t: Track, next: Bool) {
        if current == nil || queue.isEmpty || qi < 0 {
            start([t.id], at: 0)
            return
        }
        let pos = next ? qi + 1 : queue.count
        queue.insert(t.id, at: min(pos, queue.count))
        if shuffle {
            var bp = base.count
            if next, let c = current, let k = base.firstIndex(of: c.id) { bp = k + 1 }
            base.insert(t.id, at: min(bp, base.count))
        }
        qSet()
        lib.flash(next ? "Zagra jako następny" : "Dodano do kolejki")
    }

    func moveQueue(from a: Int, to b: Int) {
        guard a >= 0, a < queue.count, b >= 0, b < queue.count, a != b else { return }
        let x = queue.remove(at: a)
        queue.insert(x, at: b)
        if a == qi { qi = b }
        else if a < qi && b >= qi { qi -= 1 }
        else if a > qi && b <= qi { qi += 1 }
        qSet()
    }

    func removeFromQueue(_ j: Int) {
        guard j >= 0, j < queue.count, j != qi else { return }
        queue.remove(at: j)
        if j < qi { qi -= 1 }
        qSet()
    }

    func clearAfterCurrent() {
        guard qi + 1 < queue.count else { return }
        queue.removeSubrange((qi + 1)...)
        qSet()
    }

    private func qSet() {
        cancelPreload()
        base = shuffle ? base.filter { queue.contains($0) } : queue
        saveQueue()
    }

    private func handleRemoved(_ id: String) {
        cancelPreload()
        if current?.id == id {
            player.pause()
            player.removeAllItems()
            current = nil
            queue = []; base = []; qi = -1
            showNowPlaying = false
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            endLiveActivity()
        } else {
            let keep = queue.enumerated().filter { $0.element != id }
            let newQi = keep.firstIndex(where: { $0.offset == qi }) ?? -1
            queue = keep.map { $0.element }
            qi = newQi
            base = base.filter { $0 != id }
        }
        saveQueue()
    }

    private func trackUpdated(_ id: String) {
        if let c = current, c.id == id, let t = lib.byId[id] {
            current = t
            updateNowPlaying(full: true)
        }
    }

    // MARK: tryby

    func toggleShuffle() {
        cancelPreload()
        shuffle.toggle()
        if let c = current, !queue.isEmpty, qi >= 0 {
            if shuffle {
                base = queue
                var rest = queue
                rest.remove(at: qi)
                queue = [c.id] + rest.shuffled()
                qi = 0
            } else {
                queue = base.filter { lib.byId[$0] != nil }
                qi = queue.firstIndex(of: c.id) ?? 0
            }
            saveQueue()
        }
        savePrefs()
    }

    func cycleRepeat() {
        repeatMode = (repeatMode + 1) % 3
        if repeatMode == 2 { cancelPreload() }
        savePrefs()
    }

    func setEqualizerBand(_ index: Int, gain: Float) {
        guard index >= 0, index < 5 else { return }
        if equalizerGains.count != 5 { equalizerGains = Array(repeating: 0, count: 5) }
        equalizerGains[index] = min(12, max(-12, gain))
        Persist.store("equalizerGains", equalizerGains)
        equalizerAudio.setGains(equalizerEnabled ? equalizerGains : Array(repeating: 0, count: 5))
    }

    func setEqualizerEnabled(_ enabled: Bool) {
        equalizerEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "equalizerEnabled")
        equalizerAudio.setGains(enabled ? equalizerGains : Array(repeating: 0, count: 5))
    }

    func setEqualizerPreset(_ gains: [Float]) {
        equalizerGains = (0..<5).map { $0 < gains.count ? gains[$0] : 0 }
        equalizerEnabled = true
        Persist.store("equalizerGains", equalizerGains)
        UserDefaults.standard.set(true, forKey: "equalizerEnabled")
        equalizerAudio.setGains(equalizerGains)
    }

    func resetEqualizer() {
        setEqualizerPreset(Array(repeating: 0, count: 5))
    }

    func cycleRate() {
        let r = [0.75, 1.0, 1.25, 1.5, 2.0]
        let i = r.firstIndex(of: rate) ?? 1
        rate = r[(i + 1) % r.count]
        player.defaultRate = Float(rate)
        if isPlaying { player.rate = Float(rate) }
        savePrefs()
        updateNowPlaying(full: false)
    }

    func setSleep(minutes: Int?) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepEnd = nil
        sleepAtEnd = false
        guard let m = minutes else { return }
        sleepEnd = Date().addingTimeInterval(Double(m) * 60)
        lib.flash("Zatrzymam za \(m) min")
        sleepTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(m) * 60 * 1_000_000_000)
            if !Task.isCancelled { sleepFired() }
        }
    }

    func sleepAfterTrack() {
        setSleep(minutes: nil)
        sleepAtEnd = true
        cancelPreload()
        lib.flash("Zatrzymam po tym utworze")
    }

    private func sleepFired() {
        player.pause()
        sleepEnd = nil
        sleepTask = nil
        lib.flash("Timer: zatrzymano")
    }

    private func savePrefs() { Persist.store("prefs", Prefs(shuffle: shuffle, rep: repeatMode, rate: rate)) }
    private func saveQueue() { Persist.store("queue", QSave(q: queue, b: base, i: qi)) }

    // MARK: wznowienie po uruchomieniu

    private func resume() {
        guard current == nil else { return }
        let s = Persist.load("queue", QSave(q: [], b: [], i: -1))
        let p: LastPos? = Persist.load("last", Optional<LastPos>.none)
        var ids: [String] = []
        var ni = -1
        for (j, id) in s.q.enumerated() where lib.byId[id] != nil {
            if j == s.i { ni = ids.count }
            ids.append(id)
        }
        guard !ids.isEmpty else { return }
        var t0 = 0.0
        if ni < 0 { ni = 0 } else if let p, p.id == ids[ni] { t0 = p.t }
        queue = ids
        qi = ni
        base = shuffle && !s.b.isEmpty ? s.b.filter { lib.byId[$0] != nil } : ids
        go(ni, hold: true, at: t0)
    }

    // MARK: zdarzenia odtwarzacza

    private func tick(_ s: Double) {
        guard let cur = current else { return }
        if s.isFinite { clock.time = s }
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 {
            if abs(clock.duration - d) > 0.5 { clock.duration = d }
            if cur.duration == 0, cur.preview == nil {
                lib.setDuration(cur.id, d)
                current?.duration = d
            }
        }

        // płynne wyciszanie na końcu i wejście na początku utworu
        var f: Float = 1
        if lib.fadeOn, clock.duration > 8 {
            let left = clock.duration - clock.time
            if left < 3 { f = Float(max(0.05, left / 3)) }
            else if clock.time < 2 { f = Float(max(0.1, clock.time / 2)) }
        }
        if abs(f - fade) > 0.02 || (f == 1 && fade != 1) {
            fade = f
            applyVolume()
        }

        // wyrównanie głośności (po zakończeniu analizy pliku)
        let g = lib.normalize ? lib.gain(for: cur) : 1
        if g != gain {
            gain = g
            applyVolume()
        }

        // następny utwór ładuje się z wyprzedzeniem
        if preloaded == nil, !sleepAtEnd, repeatMode != 2, qi >= 0, qi + 1 < queue.count,
           clock.duration > 0, clock.duration - clock.time < 20 {
            preloadNext()
        }

        // odtworzone utwory zapamiętywane offline
        if lib.autoPlayed, clock.time > 15, cur.src != nil, !autoTried.contains(cur.id),
           let t = lib.byId[cur.id], t.localFile == nil {
            autoTried.insert(cur.id)
            lib.silentDownload(t)
        }

        let n = Date()
        syncLiveActivity()

        if n.timeIntervalSince(lastSave) > 3 {
            lastSave = n
            if cur.preview == nil { Persist.store("last", LastPos(id: cur.id, t: clock.time)) }
        }
    }

    private func setPlaying(_ p: Bool) {
        isPlaying = p
        updateNowPlaying(full: false)
        syncLiveActivity(force: true)
    }

    private func interruption(_ type: UInt?, _ opts: UInt?) {
        guard let type else { return }
        if type == AVAudioSession.InterruptionType.ended.rawValue,
           let opts, AVAudioSession.InterruptionOptions(rawValue: opts).contains(.shouldResume) {
            play()
        }
    }

    // MARK: Live Activity

    private func syncLiveActivity(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastActivitySync) >= 10 else { return }
        lastActivitySync = now
        guard let track = current else {
            endLiveActivity()
            return
        }
        let attributes = PlaybackActivityAttributes(trackID: track.id, title: track.title, artist: track.artist)
        let state = PlaybackActivityAttributes.ContentState(
            elapsedSeconds: max(0, clock.time),
            duration: max(0, clock.duration),
            isPlaying: isPlaying,
            playbackRate: rate,
            updatedAt: now
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard #available(iOS 16.1, *) else { return }
            if let activity = self.liveActivity, activity.attributes.trackID == track.id {
                await activity.update(using: state)
                return
            }
            if let existing = Activity<PlaybackActivityAttributes>.activities.first(where: { $0.attributes.trackID == track.id }) {
                self.liveActivity = existing
                await existing.update(using: state)
                return
            }
            for old in Activity<PlaybackActivityAttributes>.activities {
                await old.end(dismissalPolicy: .immediate)
            }
            self.liveActivity = nil
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            do {
                self.liveActivity = try Activity.request(
                    attributes: attributes,
                    contentState: state,
                    pushType: nil
                )
            } catch {
                self.lib.flash("Nie udało się uruchomić Live Activity", 2)
            }
        }
    }

    private func endLiveActivity() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            for activity in Activity<PlaybackActivityAttributes>.activities {
                await activity.end(dismissalPolicy: .immediate)
            }
            self.liveActivity = nil
        }
    }

    // MARK: ekran blokady i kolor tła

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        _ = c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }
        _ = c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        _ = c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
        _ = c.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        _ = c.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.prev() }
            return .success
        }
        _ = c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let p = e.positionTime
            Task { @MainActor in self?.seek(to: p) }
            return .success
        }
    }

    private func updateNowPlaying(full: Bool) {
        guard let t = current else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        if full {
            info[MPMediaItemPropertyTitle] = t.title
            info[MPMediaItemPropertyArtist] = t.artist
            info[MPMediaItemPropertyAlbumTitle] = t.album
            info[MPMediaItemPropertyArtwork] = nil
        }
        info[MPMediaItemPropertyPlaybackDuration] = clock.duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = clock.time
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? rate : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = rate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if full { loadArtwork(t) }
    }

    nonisolated private static func makeArtwork(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }

    private func loadArtwork(_ t: Track) {
        guard let u = lib.coverSource(t) else { return }
        let id = t.id
        Task {
            guard let img = await ImageCache.shared.image(for: u), current?.id == id else { return }
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = Self.makeArtwork(img)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    private func updateTint(_ t: Track) {
        tint = nil
        guard let u = lib.coverSource(t) else { return }
        let id = t.id
        Task {
            let c = await ImageCache.shared.tint(for: u)
            if current?.id == id { tint = c }
        }
    }
}
