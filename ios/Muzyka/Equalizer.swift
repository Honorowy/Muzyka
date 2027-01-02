import Foundation
import AVFoundation
import MediaToolbox

struct EqualizerBand: Identifiable {
    let id: Int
    let frequency: Float
    let name: String
}

final class EqualizerProcessor {
    static let bands = [
        EqualizerBand(id: 0, frequency: 60, name: "60 Hz"),
        EqualizerBand(id: 1, frequency: 250, name: "250 Hz"),
        EqualizerBand(id: 2, frequency: 1000, name: "1 kHz"),
        EqualizerBand(id: 3, frequency: 4000, name: "4 kHz"),
        EqualizerBand(id: 4, frequency: 12000, name: "12 kHz")
    ]

    private struct Coefficients {
        var b0: Float
        var b1: Float
        var b2: Float
        var a1: Float
        var a2: Float
    }

    private struct State {
        var x1: Float = 0
        var x2: Float = 0
        var y1: Float = 0
        var y2: Float = 0
    }

    private let lock = NSLock()
    private var gains: [Float] = Array(repeating: 0, count: 5)
    private var coefficients: [Coefficients] = []
    private var states: [[State]] = []
    private var sampleRate: Float = 44100

    func setGains(_ values: [Float]) {
        lock.lock()
        gains = (0..<5).map { index in
            index < values.count ? min(12, max(-12, values[index])) : 0
        }
        lock.unlock()
    }

    func prepare(sampleRate: Float, channels: Int) {
        lock.lock()
        self.sampleRate = max(8000, sampleRate)
        coefficients = Self.bands.enumerated().map { index, band in
            Self.peaking(frequency: band.frequency, gain: gains[index], sampleRate: self.sampleRate)
        }
        states = Array(repeating: Array(repeating: State(), count: max(1, channels)), count: 5)
        lock.unlock()
    }

    func process(_ audioBufferList: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard frames > 0 else { return }
        lock.lock()
        defer { lock.unlock() }

        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let channels = max(1, Int(buffer.mNumberChannels))
            let sampleCount = min(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size, frames * channels)
            let samples = data.assumingMemoryBound(to: Float.self)
            for sampleIndex in 0..<sampleCount {
                let channel = sampleIndex % channels
                var value = samples[sampleIndex]
                for band in 0..<coefficients.count {
                    let c = coefficients[band]
                    if channel >= states[band].count { continue }
                    var s = states[band][channel]
                    let output = c.b0 * value + c.b1 * s.x1 + c.b2 * s.x2 - c.a1 * s.y1 - c.a2 * s.y2
                    s.x2 = s.x1
                    s.x1 = value
                    s.y2 = s.y1
                    s.y1 = output
                    states[band][channel] = s
                    value = output
                }
                samples[sampleIndex] = value.isFinite ? value : 0
            }
        }
    }

    private static func peaking(frequency: Float, gain: Float, sampleRate: Float) -> Coefficients {
        let f = min(frequency, sampleRate * 0.45)
        let a = pow(10, gain / 40)
        let w = 2 * Float.pi * f / sampleRate
        let alpha = sin(w) / 2
        let cosW = cos(w)
        let a0 = 1 + alpha / a
        return Coefficients(
            b0: (1 + alpha * a) / a0,
            b1: (-2 * cosW) / a0,
            b2: (1 - alpha * a) / a0,
            a1: (-2 * cosW) / a0,
            a2: (1 - alpha / a) / a0
        )
    }

    func refreshCoefficients() {
        lock.lock()
        coefficients = Self.bands.enumerated().map { index, band in
            Self.peaking(frequency: band.frequency, gain: gains[index], sampleRate: sampleRate)
        }
        lock.unlock()
    }
}

private func equalizerTapInit(
    _ tap: MTAudioProcessingTap,
    _ clientInfo: UnsafeMutableRawPointer?,
    _ tapStorageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>
) {
    tapStorageOut.pointee = clientInfo
}

private func equalizerTapFinalize(_ tap: MTAudioProcessingTap) {}

private func equalizerTapPrepare(
    _ tap: MTAudioProcessingTap,
    _ maxFrames: CMItemCount,
    _ processingFormat: UnsafePointer<AudioStreamBasicDescription>
) {
    guard let storage = MTAudioProcessingTapGetStorage(tap) else { return }
    let processor = Unmanaged<EqualizerProcessor>.fromOpaque(storage).takeUnretainedValue()
    let format = processingFormat.pointee
    processor.prepare(sampleRate: format.mSampleRate > 0 ? Float(format.mSampleRate) : 44100,
                      channels: Int(format.mChannelsPerFrame))
}

private func equalizerTapUnprepare(_ tap: MTAudioProcessingTap) {}

private func equalizerTapProcess(
    _ tap: MTAudioProcessingTap,
    _ numberFrames: CMItemCount,
    _ flags: MTAudioProcessingTapFlags,
    _ bufferListInOut: UnsafeMutablePointer<AudioBufferList>,
    _ numberFramesOut: UnsafeMutablePointer<CMItemCount>,
    _ flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>
) {
    let status = MTAudioProcessingTapGetSourceAudio(
        tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut
    )
    guard status == noErr, let storage = MTAudioProcessingTapGetStorage(tap) else { return }
    let processor = Unmanaged<EqualizerProcessor>.fromOpaque(storage).takeUnretainedValue()
    processor.process(bufferListInOut, frames: Int(numberFramesOut.pointee))
}

final class EqualizerAudio {
    let processor = EqualizerProcessor()

    func apply(to item: AVPlayerItem) async {
        guard let tracks = try? await item.asset.loadTracks(withMediaType: .audio),
              let track = tracks.first else { return }
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(processor).toOpaque(),
            init: equalizerTapInit,
            finalize: equalizerTapFinalize,
            prepare: equalizerTapPrepare,
            unprepare: equalizerTapUnprepare,
            process: equalizerTapProcess
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        guard status == noErr, let tap else { return }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
    }

    func setGains(_ values: [Float]) {
        processor.setGains(values)
        processor.refreshCoefficients()
    }
}
