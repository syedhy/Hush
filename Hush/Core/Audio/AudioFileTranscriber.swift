import Accelerate
import AVFoundation
import CoreMedia
import Foundation
import UniformTypeIdentifiers

/// Decoded in-memory 16 kHz mono Float32 PCM audio from a local file.
public struct DecodedAudio: Sendable, Equatable {
    public let samples: [Float]
    public let sampleRate: Double
    public let duration: TimeInterval
    public let rms: Float

    public init(samples: [Float], sampleRate: Double, duration: TimeInterval, rms: Float) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.duration = duration
        self.rms = rms
    }
}

/// Result returned after transcribing a local audio file completely on-device.
public struct AudioFileTranscriptionResult: Sendable, Equatable {
    public let text: String
    public let fileName: String
    public let audioDuration: TimeInterval
    public let processingDuration: TimeInterval
    public let chunkCount: Int
    public let speechDetected: Bool

    public init(
        text: String,
        fileName: String,
        audioDuration: TimeInterval,
        processingDuration: TimeInterval,
        chunkCount: Int,
        speechDetected: Bool
    ) {
        self.text = text
        self.fileName = fileName
        self.audioDuration = audioDuration
        self.processingDuration = processingDuration
        self.chunkCount = chunkCount
        self.speechDetected = speechDetected
    }
}

/// User-friendly errors thrown by `AudioFileTranscriber`.
public enum AudioFileTranscriberError: Error, LocalizedError, Sendable, Equatable {
    case fileUnreadable(String)
    case unsupportedFormat(String)
    case emptyOrSilentAudio
    case audioTooLong(duration: TimeInterval, maxDuration: TimeInterval)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .fileUnreadable(detail):
            return "Couldn't read that audio file: \(detail)"
        case let .unsupportedFormat(ext):
            if ext.isEmpty {
                return "This file format isn't supported. Try M4A, WAV, MP3, AIFF, CAF, FLAC, AAC, or OGG."
            }
            return ".\(ext) files aren't supported. Try M4A, WAV, MP3, AIFF, CAF, FLAC, AAC, or OGG."
        case .emptyOrSilentAudio:
            return "No audio was detected in this file."
        case let .audioTooLong(duration, maxDuration):
            let mins = Int((duration / 60.0).rounded())
            let maxMins = Int((maxDuration / 60.0).rounded())
            return "This audio file is \(mins) minutes long. Hush currently supports files up to \(maxMins) minutes."
        case let .decodingFailed(detail):
            return "Couldn't decode the audio: \(detail)"
        }
    }
}

/// Decodes and transcribes local audio files purely in memory with zero disk persistence.
public enum AudioFileTranscriber {
    public static let targetSampleRate: Double = 16_000
    public static let targetChannelCount: AVAudioChannelCount = 1
    public static let maxDurationSeconds: TimeInterval = 3_600 // 60 minutes
    public static let chunkDurationSeconds: TimeInterval = 30.0
    public static let chunkSplitSearchSeconds: TimeInterval = 4.0
    public static let minimumRMSForSpeech: Float = 0.0002
    public static let supportedExtensions: [String] = [
        "m4a", "wav", "mp3", "aiff", "aif", "caf", "flac", "aac", "ogg"
    ]

    /// `UTType` list suitable for SwiftUI `.dropDestination` / `.fileImporter`.
    public static var supportedContentTypes: [UTType] {
        var types: [UTType] = [.mpeg4Audio, .wav, .mp3, .aiff]
        for ext in ["caf", "flac", "aac", "ogg"] {
            if let utType = UTType(filenameExtension: ext) {
                types.append(utType)
            }
        }
        types.append(.audio)
        var seen = Set<String>()
        return types.filter { seen.insert($0.identifier).inserted }
    }

    /// Returns `true` if the URL has a supported audio extension.
    public static func isSupportedFileURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if supportedExtensions.contains(ext) {
            return true
        }
        if let utType = UTType(filenameExtension: ext) {
            return utType.conforms(to: .audio)
        }
        return false
    }

    /// Decodes a local audio file into in-memory 16 kHz mono Float32 PCM samples.
    /// Uses chunked conversion so files larger than 4,096 frames are never truncated.
    public static func decodeAudioFile(
        at url: URL,
        maxDurationSeconds: TimeInterval = maxDurationSeconds
    ) async throws -> DecodedAudio {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        try Task.checkCancellation()

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            throw AudioFileTranscriberError.fileUnreadable("The file doesn't exist or is a folder.")
        }
        guard fm.isReadableFile(atPath: url.path) else {
            throw AudioFileTranscriberError.fileUnreadable("Hush doesn't have permission to read this file.")
        }

        let ext = url.pathExtension.lowercased()
        guard isSupportedFileURL(url) else {
            throw AudioFileTranscriberError.unsupportedFormat(ext)
        }

        let samples: [Float]
        do {
            samples = try decodeWithAVAudioFile(at: url, maxDurationSeconds: maxDurationSeconds)
        } catch let error as AudioFileTranscriberError {
            switch error {
            case .audioTooLong, .fileUnreadable:
                throw error
            case .unsupportedFormat, .emptyOrSilentAudio, .decodingFailed:
                samples = try await decodeWithAVAssetReader(at: url, maxDurationSeconds: maxDurationSeconds)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            samples = try await decodeWithAVAssetReader(at: url, maxDurationSeconds: maxDurationSeconds)
        }

        try Task.checkCancellation()

        guard !samples.isEmpty else {
            throw AudioFileTranscriberError.emptyOrSilentAudio
        }

        let duration = Double(samples.count) / targetSampleRate
        guard duration <= maxDurationSeconds + 1.0 else {
            throw AudioFileTranscriberError.audioTooLong(duration: duration, maxDuration: maxDurationSeconds)
        }

        let rms = vDSP.rootMeanSquare(samples)
        return DecodedAudio(
            samples: samples,
            sampleRate: targetSampleRate,
            duration: duration,
            rms: rms
        )
    }

    /// Decodes and transcribes a local audio file completely in memory using `speechEngine`.
    /// Long files are split at quiet pauses into <= 30 s chunks and reported via `onProgress`.
    public static func transcribeFile(
        at url: URL,
        using speechEngine: any SpeechEngine,
        languageCode: String? = nil,
        maxDurationSeconds: TimeInterval = maxDurationSeconds,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> AudioFileTranscriptionResult {
        let clock = ContinuousClock()
        let startInstant = clock.now
        onProgress?(0.0)

        let decoded = try await decodeAudioFile(at: url, maxDurationSeconds: maxDurationSeconds)
        guard decoded.rms >= minimumRMSForSpeech, decoded.samples.count >= 1_600 else {
            throw AudioFileTranscriberError.emptyOrSilentAudio
        }

        onProgress?(0.15)
        try Task.checkCancellation()

        let chunks = splitIntoChunks(decoded.samples, sampleRate: decoded.sampleRate)
        var transcripts: [String] = []
        transcripts.reserveCapacity(chunks.count)
        var detectedAnySpeech = false

        for (index, range) in chunks.enumerated() {
            try Task.checkCancellation()
            let slice = Array(decoded.samples[range])
            let request = TranscriptionRequest(
                samples: slice,
                sampleRate: decoded.sampleRate,
                languageCode: languageCode
            )
            let result = try await speechEngine.transcribe(request)
            let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                transcripts.append(trimmed)
                detectedAnySpeech = true
            } else if result.speechDetected {
                detectedAnySpeech = true
            }

            let chunkFraction = Double(index + 1) / Double(max(1, chunks.count))
            onProgress?(0.15 + 0.85 * chunkFraction)
        }

        let elapsed = startInstant.duration(to: clock.now)
        let processingDuration =
            Double(elapsed.components.seconds) +
            Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000.0

        let joinedText = transcripts.joined(separator: " ")
        return AudioFileTranscriptionResult(
            text: joinedText,
            fileName: url.lastPathComponent,
            audioDuration: decoded.duration,
            processingDuration: processingDuration,
            chunkCount: chunks.count,
            speechDetected: detectedAnySpeech
        )
    }

    /// Splits PCM samples into <= `chunkDurationSeconds` ranges, preferring quiet RMS valleys
    /// inside the final `chunkSplitSearchSeconds` window so words are rarely split mid-utterance.
    public static func splitIntoChunks(
        _ samples: [Float],
        sampleRate: Double = targetSampleRate,
        maxChunkDuration: TimeInterval = chunkDurationSeconds,
        searchWindowDuration: TimeInterval = chunkSplitSearchSeconds
    ) -> [Range<Int>] {
        let maxChunkSamples = max(1, Int((maxChunkDuration * sampleRate).rounded()))
        guard samples.count > maxChunkSamples else {
            return samples.isEmpty ? [] : [0..<samples.count]
        }

        let searchSamples = min(maxChunkSamples / 2, Int((searchWindowDuration * sampleRate).rounded()))
        let windowSamples = max(1, Int((0.25 * sampleRate).rounded())) // 250 ms RMS valley probe

        var ranges: [Range<Int>] = []
        var start = 0

        while start < samples.count {
            let remaining = samples.count - start
            if remaining <= maxChunkSamples {
                ranges.append(start..<samples.count)
                break
            }

            let nominalEnd = start + maxChunkSamples
            let searchStart = max(start + windowSamples, nominalEnd - searchSamples)
            var bestSplit = nominalEnd
            var lowestRMS: Float = .greatestFiniteMagnitude

            if searchStart < nominalEnd - windowSamples {
                let step = max(1, windowSamples / 2)
                var pos = searchStart
                while pos + windowSamples <= nominalEnd {
                    let windowSlice = Array(samples[pos..<(pos + windowSamples)])
                    let rms = vDSP.rootMeanSquare(windowSlice)
                    if rms < lowestRMS {
                        lowestRMS = rms
                        bestSplit = pos + (windowSamples / 2)
                    }
                    pos += step
                }
            }

            if bestSplit <= start {
                bestSplit = nominalEnd
            }

            ranges.append(start..<bestSplit)
            start = bestSplit
        }

        return ranges
    }

    // MARK: - AVAudioFile Chunked Decoder

    private static func decodeWithAVAudioFile(
        at url: URL,
        maxDurationSeconds: TimeInterval
    ) throws -> [Float] {
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            throw AudioFileTranscriberError.decodingFailed(error.localizedDescription)
        }

        let inputFormat = audioFile.processingFormat
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioFileTranscriberError.decodingFailed("Invalid audio format metadata.")
        }

        let estimatedDuration = Double(audioFile.length) / inputFormat.sampleRate
        if estimatedDuration > maxDurationSeconds + 1.0 {
            throw AudioFileTranscriberError.audioTooLong(
                duration: estimatedDuration,
                maxDuration: maxDurationSeconds
            )
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: targetChannelCount,
            interleaved: false
        ) else {
            throw AudioFileTranscriberError.decodingFailed("Unable to configure target audio format.")
        }

        let readChunkFrames: AVAudioFrameCount = 16_384
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: readChunkFrames) else {
            throw AudioFileTranscriberError.decodingFailed("Unable to allocate audio read buffer.")
        }

        let expectedOutputSamples = max(
            0,
            Int(ceil(Double(audioFile.length) * (targetSampleRate / inputFormat.sampleRate))) + 1_024
        )
        var outputSamples: [Float] = []
        outputSamples.reserveCapacity(min(expectedOutputSamples, Int(targetSampleRate * maxDurationSeconds)))

        // Fast path: already 16 kHz mono non-interleaved Float32.
        if inputFormat.commonFormat == .pcmFormatFloat32,
           inputFormat.channelCount == targetChannelCount,
           !inputFormat.isInterleaved,
           abs(inputFormat.sampleRate - targetSampleRate) <= 1.0 {
            while audioFile.framePosition < audioFile.length {
                try Task.checkCancellation()
                readBuffer.frameLength = 0
                try audioFile.read(into: readBuffer, frameCount: readChunkFrames)
                let framesRead = Int(readBuffer.frameLength)
                if framesRead == 0 { break }
                if let channelData = readBuffer.floatChannelData?[0] {
                    outputSamples.append(contentsOf: UnsafeBufferPointer(start: channelData, count: framesRead))
                }
            }
            return outputSamples
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw AudioFileTranscriberError.decodingFailed("Unsupported audio channel or sample-rate conversion.")
        }

        let ratio = targetSampleRate / inputFormat.sampleRate
        let outputChunkCapacity = AVAudioFrameCount(max(4_096, ceil(Double(readChunkFrames) * ratio) + 1_024))
        guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputChunkCapacity) else {
            throw AudioFileTranscriberError.decodingFailed("Unable to allocate audio conversion buffer.")
        }

        final class SingleChunkFeed: @unchecked Sendable {
            var buffer: AVAudioPCMBuffer?
            var supplied = false
        }

        let feed = SingleChunkFeed()
        while audioFile.framePosition < audioFile.length {
            try Task.checkCancellation()
            readBuffer.frameLength = 0
            try audioFile.read(into: readBuffer, frameCount: readChunkFrames)
            if readBuffer.frameLength == 0 {
                break
            }

            feed.buffer = readBuffer
            feed.supplied = false

            while true {
                convertedBuffer.frameLength = 0
                var conversionError: NSError?
                let status = converter.convert(to: convertedBuffer, error: &conversionError) { _, outStatus in
                    if !feed.supplied, let buffer = feed.buffer {
                        feed.supplied = true
                        outStatus.pointee = .haveData
                        return buffer
                    }
                    outStatus.pointee = .noDataNow
                    return nil
                }

                if let conversionError {
                    throw AudioFileTranscriberError.decodingFailed(conversionError.localizedDescription)
                }
                if status == .error {
                    throw AudioFileTranscriberError.decodingFailed("AVAudioConverter returned an error.")
                }

                let framesOut = Int(convertedBuffer.frameLength)
                if framesOut > 0, let channelData = convertedBuffer.floatChannelData?[0] {
                    outputSamples.append(contentsOf: UnsafeBufferPointer(start: channelData, count: framesOut))
                }

                if status == .inputRanDry || status == .endOfStream || framesOut == 0 {
                    break
                }
            }
        }

        // Drain any remaining resampler tail at EOF so no trailing frames are truncated.
        feed.buffer = nil
        feed.supplied = true
        while true {
            try Task.checkCancellation()
            convertedBuffer.frameLength = 0
            var conversionError: NSError?
            let status = converter.convert(to: convertedBuffer, error: &conversionError) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if let conversionError {
                throw AudioFileTranscriberError.decodingFailed(conversionError.localizedDescription)
            }
            if status == .error {
                throw AudioFileTranscriberError.decodingFailed("AVAudioConverter returned an error.")
            }
            let framesOut = Int(convertedBuffer.frameLength)
            if framesOut > 0, let channelData = convertedBuffer.floatChannelData?[0] {
                outputSamples.append(contentsOf: UnsafeBufferPointer(start: channelData, count: framesOut))
            }
            if status == .endOfStream || framesOut == 0 {
                break
            }
        }

        return outputSamples
    }

    // MARK: - AVAssetReader Fallback Decoder

    private static func decodeWithAVAssetReader(
        at url: URL,
        maxDurationSeconds: TimeInterval
    ) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let durationCMTime = try await asset.load(.duration)
        let durationSeconds = durationCMTime.isNumeric ? durationCMTime.seconds : 0
        if durationSeconds > maxDurationSeconds + 1.0 {
            throw AudioFileTranscriberError.audioTooLong(
                duration: durationSeconds,
                maxDuration: maxDurationSeconds
            )
        }

        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first else {
            throw AudioFileTranscriberError.decodingFailed("No audio track found in this file.")
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw AudioFileTranscriberError.decodingFailed(error.localizedDescription)
        }

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSampleRate,
            AVNumberOfChannelsKey: Int(targetChannelCount),
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw AudioFileTranscriberError.decodingFailed("Couldn't configure audio reader output.")
        }
        reader.add(output)

        guard reader.startReading() else {
            let reason = reader.error?.localizedDescription ?? "Failed to start reading audio."
            throw AudioFileTranscriberError.decodingFailed(reason)
        }
        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        let maxAllowedSamples = Int(ceil((maxDurationSeconds + 1.0) * targetSampleRate))
        var samples: [Float] = []
        if durationSeconds > 0 {
            samples.reserveCapacity(min(Int(ceil(durationSeconds * targetSampleRate)), Int(targetSampleRate * maxDurationSeconds)))
        }

        while reader.status == .reading {
            try Task.checkCancellation()
            guard let sampleBuffer = output.copyNextSampleBuffer() else {
                break
            }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                continue
            }
            let totalLength = CMBlockBufferGetDataLength(blockBuffer)
            guard totalLength >= MemoryLayout<Float>.size else {
                continue
            }
            let floatCount = totalLength / MemoryLayout<Float>.size
            if samples.count + floatCount > maxAllowedSamples {
                let estimatedDuration = Double(samples.count + floatCount) / targetSampleRate
                throw AudioFileTranscriberError.audioTooLong(
                    duration: estimatedDuration,
                    maxDuration: maxDurationSeconds
                )
            }
            var chunk = [Float](repeating: 0, count: floatCount)
            let status = chunk.withUnsafeMutableBytes { rawBuffer -> OSStatus in
                guard let baseAddress = rawBuffer.baseAddress else { return kCMBlockBufferBadOffsetParameterErr }
                return CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: floatCount * MemoryLayout<Float>.size,
                    destination: baseAddress
                )
            }
            guard status == noErr else {
                throw AudioFileTranscriberError.decodingFailed("Failed reading decoded PCM buffer.")
            }
            samples.append(contentsOf: chunk)
        }

        if reader.status == .failed {
            let reason = reader.error?.localizedDescription ?? "Unknown decoding error."
            throw AudioFileTranscriberError.decodingFailed(reason)
        }

        return samples
    }
}
