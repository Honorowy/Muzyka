import ActivityKit
import Foundation

struct PlaybackActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var elapsedSeconds: Double
        var duration: Double
        var isPlaying: Bool
        var playbackRate: Double
        var updatedAt: Date
    }

    var trackID: String
    var title: String
    var artist: String
}
