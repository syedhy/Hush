import AppKit
import Foundation

/// Contract for subtle non-blocking dictation sound effects.
@MainActor
protocol SoundFeedbackProviding: AnyObject {
    func playListeningStarted()
    func playFinished()
    func playCopied()
}

/// Synthesizes warm, soft in-memory chimes and plays them non-blockingly via `NSSound`.
@MainActor
final class SoundFeedbackService: NSObject, SoundFeedbackProviding {
    struct ToneSegment: Sendable {
        let frequencyHz: Double
        let durationSeconds: Double
        let harmonicBlend: Double
        let amplitude: Double
    }

    nonisolated static let sampleRate: Double = 44_100
    nonisolated static let defaultAmplitude: Double = 0.18

    let listeningStartedWAVData: Data
    let finishedWAVData: Data
    let copiedWAVData: Data

    private var activeSounds: [ObjectIdentifier: NSSound] = [:]
    private let soundPlayHandler: (@MainActor (Data) -> Void)?

    init(soundPlayHandler: (@MainActor (Data) -> Void)? = nil) {
        self.soundPlayHandler = soundPlayHandler
        self.listeningStartedWAVData = Self.synthesizeWAVData(segments: [
            ToneSegment(frequencyHz: 523.25, durationSeconds: 0.055, harmonicBlend: 0.16, amplitude: Self.defaultAmplitude), // C5
            ToneSegment(frequencyHz: 783.99, durationSeconds: 0.075, harmonicBlend: 0.14, amplitude: Self.defaultAmplitude)  // G5
        ])
        self.finishedWAVData = Self.synthesizeWAVData(segments: [
            ToneSegment(frequencyHz: 783.99, durationSeconds: 0.045, harmonicBlend: 0.14, amplitude: Self.defaultAmplitude), // G5
            ToneSegment(frequencyHz: 1046.50, durationSeconds: 0.070, harmonicBlend: 0.10, amplitude: Self.defaultAmplitude) // C6
        ])
        self.copiedWAVData = Self.synthesizeWAVData(segments: [
            ToneSegment(frequencyHz: 659.25, durationSeconds: 0.095, harmonicBlend: 0.12, amplitude: Self.defaultAmplitude * 0.9) // E5
        ])
        super.init()
    }

    func playListeningStarted() {
        play(data: listeningStartedWAVData)
    }

    func playFinished() {
        play(data: finishedWAVData)
    }

    func playCopied() {
        play(data: copiedWAVData)
    }

    private func play(data: Data) {
        if let soundPlayHandler {
            soundPlayHandler(data)
            return
        }
        guard let sound = NSSound(data: data) else { return }
        let key = ObjectIdentifier(sound)
        activeSounds[key] = sound
        sound.delegate = self
        if !sound.play() {
            activeSounds.removeValue(forKey: key)
        }
    }

    /// Synthesizes a 16-bit mono PCM WAV buffer from warm sine-harmonic tone segments.
    nonisolated static func synthesizeWAVData(segments: [ToneSegment]) -> Data {
        let rate = sampleRate
        var pcmSamples: [Int16] = []
        let totalSamplesEstimate = segments.reduce(0) { $0 + max(1, Int((rate * $1.durationSeconds).rounded())) }
        pcmSamples.reserveCapacity(totalSamplesEstimate)

        for segment in segments {
            let count = max(1, Int((rate * segment.durationSeconds).rounded()))
            let attackSamples = max(1, Int(rate * 0.008))
            let releaseStart = max(attackSamples, count - max(1, Int(rate * 0.024)))

            for i in 0..<count {
                let t = Double(i) / rate
                let fundamental = sin(2.0 * .pi * segment.frequencyHz * t)
                let overtone = sin(2.0 * .pi * (segment.frequencyHz * 2.0) * t)
                let rawWave = (1.0 - segment.harmonicBlend) * fundamental + segment.harmonicBlend * overtone

                // Smooth raised-cosine attack and exponential-cosine decay prevent any clicks.
                let attackGain: Double
                if i < attackSamples {
                    let progress = Double(i) / Double(attackSamples)
                    attackGain = 0.5 * (1.0 - cos(.pi * progress))
                } else {
                    attackGain = 1.0
                }

                let decayProgress = Double(i) / Double(count)
                let naturalDecay = exp(-2.2 * decayProgress)

                let releaseGain: Double
                if i >= releaseStart {
                    let tailCount = max(1, count - releaseStart)
                    let progress = Double(i - releaseStart) / Double(tailCount)
                    releaseGain = 0.5 * (1.0 + cos(.pi * progress))
                } else {
                    releaseGain = 1.0
                }

                let sampleValue = max(-1.0, min(1.0, rawWave * segment.amplitude * attackGain * naturalDecay * releaseGain))
                let quantized = Int16((sampleValue * Double(Int16.max)).rounded())
                pcmSamples.append(quantized)
            }
        }

        return encodePCM16MonoWAV(samples: pcmSamples, sampleRate: UInt32(rate))
    }

    nonisolated private static func encodePCM16MonoWAV(samples: [Int16], sampleRate: UInt32) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = UInt32(bitsPerSample / 8)
        let dataByteCount = UInt32(samples.count) * bytesPerSample
        let chunkSize = UInt32(36) + dataByteCount
        let byteRate = sampleRate * UInt32(numChannels) * bytesPerSample
        let blockAlign = numChannels * UInt16(bytesPerSample)

        var data = Data()
        data.reserveCapacity(44 + Int(dataByteCount))

        func appendASCII(_ text: StaticString) {
            text.withUTF8Buffer { buffer in
                data.append(buffer)
            }
        }

        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes in
                data.append(contentsOf: bytes)
            }
        }

        appendASCII("RIFF")
        appendLE(chunkSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE(UInt32(16))        // PCM subchunk size
        appendLE(UInt16(1))         // AudioFormat = 1 (PCM)
        appendLE(numChannels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        appendASCII("data")
        appendLE(dataByteCount)

        for sample in samples {
            appendLE(sample)
        }

        return data
    }
}

extension SoundFeedbackService: NSSoundDelegate {
    nonisolated func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
        let key = ObjectIdentifier(sound)
        Task { @MainActor [weak self] in
            self?.activeSounds.removeValue(forKey: key)
        }
    }
}
