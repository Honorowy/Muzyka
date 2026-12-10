import SwiftUI

@main
@MainActor
struct MuzykaApp: App {
    @StateObject private var lib: LibraryStore
    @StateObject private var player: PlayerStore

    init() {
        let l = LibraryStore()
        _lib = StateObject(wrappedValue: l)
        _player = StateObject(wrappedValue: PlayerStore(lib: l))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(lib)
                .environmentObject(player)
                .tint(Color.brand)
        }
    }
}
