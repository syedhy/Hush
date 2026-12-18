import CryptoKit
import Foundation
import Observation

// MARK: - Manifest & Verification Types

/// Cryptographic digest specification for a pinned HuggingFace model file.
public enum ModelChecksum: Sendable, Equatable, Hashable {
    /// Git-LFS object SHA-256 hex digest.
    case sha256(String)
    /// Non-LFS Git blob SHA-1 hex digest computed over `"blob <size>\0" + bytes`.
    case gitBlobSHA1(String)
}

/// Single file entry in a pinned model manifest.
public struct ModelFileSpec: Sendable, Equatable, Hashable {
    public let relativePath: String
    public let sizeBytes: Int64
    public let checksum: ModelChecksum

    public init(relativePath: String, sizeBytes: Int64, checksum: ModelChecksum) {
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.checksum = checksum
    }
}

/// Pinned HuggingFace repository manifest for an offline CoreML model bundle.
public struct ModelManifest: Sendable, Equatable {
    public let id: String
    public let repository: String
    public let revision: String
    public let files: [ModelFileSpec]
    public let requiredCompiledBundles: [String]

    public var totalSizeBytes: Int64 {
        files.reduce(0) { $0 + $1.sizeBytes }
    }

    public func downloadURL(for file: ModelFileSpec) -> URL {
        let base = "https://huggingface.co/\(repository)/resolve/\(revision)/"
        return URL(string: base + file.relativePath)!
    }
}

// MARK: - ModelManager State & Errors

/// Published download/verification state for UI & coordinator observation.
public enum ModelManagerState: Sendable, Equatable {
    case idle
    case checking
    case downloading(progress: Double, currentFile: String)
    case verifying
    case ready(asrDirectory: URL, vadModelDirectory: URL)
    case failed(String)
}

/// Errors surfaced by `ModelManager`.
public enum ModelManagerError: Error, LocalizedError, Sendable, Equatable {
    case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case downloadFailed(file: String, reason: String)
    case htmlResponseReceived(file: String)
    case invalidHTTPStatus(file: String, statusCode: Int)
    case fileSizeMismatch(file: String, expected: Int64, actual: Int64)
    case checksumMismatch(file: String, expected: String, actual: String)
    case invalidCompiledBundle(bundle: String, reason: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case let .insufficientDiskSpace(requiredBytes, availableBytes):
            let reqMB = Double(requiredBytes) / 1_048_576.0
            let availMB = Double(availableBytes) / 1_048_576.0
            return String(format: "Insufficient disk space: %.0f MB required, %.0f MB available.", reqMB, availMB)
        case let .downloadFailed(file, reason):
            return "Download failed for \(file): \(reason)"
        case let .htmlResponseReceived(file):
            return "Received an unexpected HTML response instead of model data for \(file)."
        case let .invalidHTTPStatus(file, statusCode):
            return "HTTP \(statusCode) while downloading \(file)."
        case let .fileSizeMismatch(file, expected, actual):
            return "Size mismatch for \(file): expected \(expected) bytes, got \(actual) bytes."
        case let .checksumMismatch(file, expected, actual):
            return "Checksum mismatch for \(file): expected \(expected), got \(actual)."
        case let .invalidCompiledBundle(bundle, reason):
            return "Invalid CoreML bundle \(bundle): \(reason)"
        case .cancelled:
            return "Model download was cancelled."
        }
    }
}

// MARK: - Pinned Manifests

extension ModelManifest {
    /// Pinned Parakeet Ultra CoreML manifest (`FluidInference/parakeet-ultra-coreml`).
    public static let parakeetUltra = ModelManifest(
        id: "parakeet-ultra-coreml",
        repository: "FluidInference/parakeet-ultra-coreml",
        revision: "95eaa59a39d4394f047a4dc5cce480388a60d1b6",
        files: [
            // Preprocessor.mlmodelc
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/coremldata.bin",
                sizeBytes: 486,
                checksum: .sha256("dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/metadata.json",
                sizeBytes: 2_841,
                checksum: .gitBlobSHA1("06162c58cf2f5343a0e60f36f843bcdf3cc58527")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/model.mil",
                sizeBytes: 28_181,
                checksum: .gitBlobSHA1("f987e2479228436c49189aa47edb376db74dcff5")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/weights/weight.bin",
                sizeBytes: 491_072,
                checksum: .sha256("129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea")
            ),
            // Encoder.mlmodelc
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("d87101d824d6723cf95304da33755c3c60e762663b9ef2b0c4bd0aa166a09a0d")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/coremldata.bin",
                sizeBytes: 514,
                checksum: .sha256("397a84a4062f563cbc5f56077c674f09a61d85be5090f61d2f1932afb92ac0fe")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/model.mil",
                sizeBytes: 1_002_653,
                checksum: .gitBlobSHA1("8c5c9915fc71bb7e9b0be1e7b55e38ec6a007e7f")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/weights/weight.bin",
                sizeBytes: 594_211_328,
                checksum: .sha256("315ba01f33cadbf601d43ac7f5c86208b7aa75fdaa34705c9869d5abe3521c9b")
            ),
            // Decoder.mlmodelc
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("fe92b6cfaa012abd5248c0bc877832f19807015abffc60d87b8ccc8ccb48b3b5")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/coremldata.bin",
                sizeBytes: 560,
                checksum: .sha256("3b06e66768f0df7e21795f50e2b29300e33eeb1a2579dc42c695279c2d308497")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/model.mil",
                sizeBytes: 13_110,
                checksum: .gitBlobSHA1("36dcd5cbb71d13f42a177427ddbab7539e0d167e")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/weights/weight.bin",
                sizeBytes: 23_604_992,
                checksum: .sha256("02a0d219f281b9665bc10c8768649403b2eebbbf4b44c627041d948e0de11bb4")
            ),
            // JointDecisionv3.mlmodelc
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("68d38ca646aebafa7a9329e2efda50f5767c49e89fdb5f77f212072bb66f97c4")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/coremldata.bin",
                sizeBytes: 592,
                checksum: .sha256("5e3af5a4ce686f6c237cadbd9284e10d333bc0e1546633cd0e430e6194044bc4")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/model.mil",
                sizeBytes: 11_777,
                checksum: .gitBlobSHA1("be552d46f98f9dc9b242b0d1659833db60aa3f83")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/weights/weight.bin",
                sizeBytes: 12_642_764,
                checksum: .sha256("3f310b85b82341c53ec383025ab094a4e462ee1c592e1ad7c6bfe39cff66ca25")
            ),
            // Vocabulary
            ModelFileSpec(
                relativePath: "parakeet_vocab.json",
                sizeBytes: 151_122,
                checksum: .gitBlobSHA1("c684822ec3b671ebc449c433a7012398d39b8bb0")
            )
        ],
        requiredCompiledBundles: [
            "Preprocessor.mlmodelc",
            "Encoder.mlmodelc",
            "Decoder.mlmodelc",
            "JointDecisionv3.mlmodelc"
        ]
    )

    /// Pinned Silero VAD v6.2.1 CoreML manifest (`FluidInference/silero-vad-coreml`).
    public static let sileroVAD = ModelManifest(
        id: "silero-vad-coreml",
        repository: "FluidInference/silero-vad-coreml",
        revision: "b419383c55c110e2c9271fa6ee0ea83d03c70d96",
        files: [
            ModelFileSpec(
                relativePath: "silero-vad-unified-256ms-v6.2.1.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("8067594eb3126ab8318af507f0c00cabfed40d5fedb8a0ee5075dd02e903d909")
            ),
            ModelFileSpec(
                relativePath: "silero-vad-unified-256ms-v6.2.1.mlmodelc/coremldata.bin",
                sizeBytes: 625,
                checksum: .sha256("7db35a4fd995222a7fb0129713473b15d1462572ab4a2e5e4d56bcaad9e40f41")
            ),
            ModelFileSpec(
                relativePath: "silero-vad-unified-256ms-v6.2.1.mlmodelc/metadata.json",
                sizeBytes: 3_335,
                checksum: .gitBlobSHA1("8ecdc26edff98896279d325d0dfffc46a65f5f53")
            ),
            ModelFileSpec(
                relativePath: "silero-vad-unified-256ms-v6.2.1.mlmodelc/model.mil",
                sizeBytes: 176_918,
                checksum: .gitBlobSHA1("adf9d2a7d9a4c02164644ff7c5d864d08eb409a9")
            ),
            ModelFileSpec(
                relativePath: "silero-vad-unified-256ms-v6.2.1.mlmodelc/weights/weight.bin",
                sizeBytes: 882_304,
                checksum: .sha256("53ecc8b5081146140ab654c89109cf001f2183abddd7a2411c5081feeffff063")
            )
        ],
        requiredCompiledBundles: [
            "silero-vad-unified-256ms-v6.2.1.mlmodelc"
        ]
    )
}

// MARK: - ModelManager

/// Manages app-isolated speech model storage, resumable downloads, and integrity verification.
@MainActor
@Observable
public final class ModelManager {
    public private(set) var state: ModelManagerState = .idle

    public let modelsRootDirectory: URL
    public let asrManifest: ModelManifest
    public let vadManifest: ModelManifest

    private let session: URLSession
    private var activeTask: Task<Void, Never>?
    private var activeDownloadTask: Task<Void, Error>?
    private var activeDownloadID: UUID?

    public static var defaultModelsRootDirectory: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!
        return appSupport
            .appendingPathComponent("Hush", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    public init(
        modelsRootDirectory: URL = ModelManager.defaultModelsRootDirectory,
        asrManifest: ModelManifest = .parakeetUltra,
        vadManifest: ModelManifest = .sileroVAD,
        session: URLSession? = nil
    ) {
        self.modelsRootDirectory = modelsRootDirectory
        self.asrManifest = asrManifest
        self.vadManifest = vadManifest
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 3_600
            config.waitsForConnectivity = true
            self.session = URLSession(configuration: config)
        }
    }

    public var asrModelDirectory: URL {
        directory(for: asrManifest)
    }

    public var vadModelDirectory: URL {
        directory(for: vadManifest)
    }

    public func directory(for manifest: ModelManifest) -> URL {
        modelsRootDirectory
            .appendingPathComponent(manifest.id, isDirectory: true)
            .appendingPathComponent(manifest.revision, isDirectory: true)
    }

    /// Checks whether both pinned models are already present and verified on disk.
    public func checkLocalAvailability() -> Bool {
        state = .checking
        let asrReady = Self.isManifestVerifiedOnDisk(asrManifest, at: asrModelDirectory)
        let vadReady = Self.isManifestVerifiedOnDisk(vadManifest, at: vadModelDirectory)
        if asrReady && vadReady {
            state = .ready(asrDirectory: asrModelDirectory, vadModelDirectory: vadModelDirectory)
            return true
        }
        state = .idle
        return false
    }

    /// Downloads (with resume) and verifies both pinned models, then promotes them atomically.
    public func ensureModelsAvailable() async throws {
        if checkLocalAvailability() {
            return
        }

        cancelDownload()

        let downloadID = UUID()
        activeDownloadID = downloadID

        let root = modelsRootDirectory
        let asr = asrManifest
        let vad = vadManifest
        let urlSession = session

        let updateProgress: @Sendable (Double, String) -> Void = { [weak self] progress, fileName in
            Task { @MainActor [weak self] in
                guard let self, self.activeDownloadID == downloadID else { return }
                self.state = .downloading(progress: progress, currentFile: fileName)
            }
        }
        let updateVerifying: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.activeDownloadID == downloadID else { return }
                self.state = .verifying
            }
        }

        let task = Task.detached(priority: .userInitiated) {
            try Self.prepareModelsRootDirectory(at: root)

            let manifests = [vad, asr]
            let totalBytes = manifests.reduce(Int64(0)) { $0 + $1.totalSizeBytes }
            let existingBytes = manifests.reduce(Int64(0)) { acc, manifest in
                let targetDir = root
                    .appendingPathComponent(manifest.id, isDirectory: true)
                    .appendingPathComponent(manifest.revision, isDirectory: true)
                return acc + (Self.isManifestVerifiedOnDisk(manifest, at: targetDir) ? manifest.totalSizeBytes : 0)
            }
            let remainingBytes = max(0, totalBytes - existingBytes)
            try Self.preflightDiskSpace(for: remainingBytes, at: root)

            var completedBytes: Int64 = existingBytes

            for manifest in manifests {
                try Task.checkCancellation()
                let finalDir = root
                    .appendingPathComponent(manifest.id, isDirectory: true)
                    .appendingPathComponent(manifest.revision, isDirectory: true)
                if Self.isManifestVerifiedOnDisk(manifest, at: finalDir) {
                    continue
                }

                let stagingRoot = root.appendingPathComponent(".staging", isDirectory: true)
                try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
                let stagingDir = stagingRoot.appendingPathComponent(
                    "\(manifest.id)-\(UUID().uuidString)",
                    isDirectory: true
                )
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

                do {
                    for file in manifest.files {
                        try Task.checkCancellation()
                        let currentFileName = (file.relativePath as NSString).lastPathComponent
                        let baseCompleted = completedBytes

                        try await Self.downloadFileWithResume(
                            file,
                            from: manifest.downloadURL(for: file),
                            into: stagingDir,
                            session: urlSession
                        ) { fileBytesDownloaded in
                            let overall = Double(baseCompleted + fileBytesDownloaded) / Double(max(1, totalBytes))
                            let clamped = min(max(overall, 0.0), 1.0)
                            updateProgress(clamped, currentFileName)
                        }

                        completedBytes += file.sizeBytes
                        let overall = Double(completedBytes) / Double(max(1, totalBytes))
                        updateProgress(min(max(overall, 0.0), 1.0), currentFileName)
                    }

                    updateVerifying()

                    try Self.verifyStagedManifest(manifest, at: stagingDir)
                    try Self.promoteStagedDirectory(stagingDir, to: finalDir)
                } catch {
                    try? FileManager.default.removeItem(at: stagingDir)
                    throw error
                }
            }
        }

        activeDownloadTask = task
        let wrapper = Task { [weak self] in
            do {
                try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                await MainActor.run {
                    guard let self, self.activeDownloadID == downloadID else { return }
                    self.activeDownloadID = nil
                    self.activeDownloadTask = nil
                    self.activeTask = nil
                    self.state = .ready(
                        asrDirectory: self.asrModelDirectory,
                        vadModelDirectory: self.vadModelDirectory
                    )
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard let self, self.activeDownloadID == downloadID else { return }
                    self.activeDownloadID = nil
                    self.activeDownloadTask = nil
                    self.activeTask = nil
                    self.state = .idle
                }
            } catch {
                await MainActor.run {
                    guard let self, self.activeDownloadID == downloadID else { return }
                    self.activeDownloadID = nil
                    self.activeDownloadTask = nil
                    self.activeTask = nil
                    self.state = .failed(error.localizedDescription)
                }
            }
        }
        activeTask = wrapper
        try await task.value
    }

    public func cancelDownload() {
        activeDownloadID = nil
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeTask?.cancel()
        activeTask = nil
        state = .idle
    }

    /// Removes all downloaded models and staging artifacts under `Hush/Models/`.
    public func deleteModels() throws {
        cancelDownload()
        let fm = FileManager.default
        if fm.fileExists(atPath: modelsRootDirectory.path) {
            try fm.removeItem(at: modelsRootDirectory)
        }
        state = .idle
    }
}

// MARK: - Storage, Preflight, Download & Verification Helpers

extension ModelManager {
    private nonisolated static let verifiedMarkerFileName = ".verified"
    private nonisolated static let diskSpaceSafetyMultiplier = 2.5

    /// Ensures `Hush/Models/` exists and is excluded from Time Machine backups.
    public nonisolated static func prepareModelsRootDirectory(at rootURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        var mutableURL = rootURL
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try mutableURL.setResourceValues(resourceValues)
    }

    /// Verifies available disk space is at least `2.5 * remainingBytes`.
    public nonisolated static func preflightDiskSpace(for remainingBytes: Int64, at directoryURL: URL) throws {
        guard remainingBytes > 0 else { return }
        let values = try directoryURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let available = values.volumeAvailableCapacityForImportantUsage ?? 0
        let required = Int64(ceil(Double(remainingBytes) * diskSpaceSafetyMultiplier))
        guard available >= required else {
            throw ModelManagerError.insufficientDiskSpace(requiredBytes: required, availableBytes: available)
        }
    }

    /// Returns `true` if `.verified` exists and all manifest files + `.mlmodelc` bundles pass validation.
    public nonisolated static func isManifestVerifiedOnDisk(_ manifest: ModelManifest, at directoryURL: URL) -> Bool {
        let fm = FileManager.default
        let markerURL = directoryURL.appendingPathComponent(verifiedMarkerFileName)
        guard fm.fileExists(atPath: markerURL.path) else {
            return false
        }
        do {
            try verifyStagedManifest(manifest, at: directoryURL, verifyChecksums: false)
            return true
        } catch {
            return false
        }
    }

    /// Validates all files (sizes, optional checksums, no `.partial` leftovers) and `.mlmodelc` bundles.
    public nonisolated static func verifyStagedManifest(
        _ manifest: ModelManifest,
        at directoryURL: URL,
        verifyChecksums: Bool = true
    ) throws {
        let fm = FileManager.default
        for file in manifest.files {
            let fileURL = directoryURL.appendingPathComponent(file.relativePath)
            guard fm.fileExists(atPath: fileURL.path) else {
                throw ModelManagerError.fileSizeMismatch(file: file.relativePath, expected: file.sizeBytes, actual: 0)
            }
            let attrs = try fm.attributesOfItem(atPath: fileURL.path)
            let actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? -1
            guard actualSize == file.sizeBytes else {
                throw ModelManagerError.fileSizeMismatch(
                    file: file.relativePath,
                    expected: file.sizeBytes,
                    actual: actualSize
                )
            }
            if verifyChecksums {
                try verifyFileChecksum(at: fileURL, expectedSize: file.sizeBytes, checksum: file.checksum)
            }
        }

        for bundleName in manifest.requiredCompiledBundles {
            let bundleURL = directoryURL.appendingPathComponent(bundleName, isDirectory: true)
            try validateCompiledModelBundle(at: bundleURL)
        }
    }

    /// Validates `.mlmodelc` structural completeness (`coremldata.bin`, `model.mil` closing `}`, no `.partial`).
    public nonisolated static func validateCompiledModelBundle(at bundleURL: URL) throws {
        let fm = FileManager.default
        let bundleName = bundleURL.lastPathComponent
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: bundleURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw ModelManagerError.invalidCompiledBundle(bundle: bundleName, reason: "Directory missing.")
        }

        let coreMLDataURL = bundleURL.appendingPathComponent("coremldata.bin")
        guard fm.fileExists(atPath: coreMLDataURL.path) else {
            throw ModelManagerError.invalidCompiledBundle(bundle: bundleName, reason: "Missing coremldata.bin.")
        }
        let coreMLDataAttrs = try fm.attributesOfItem(atPath: coreMLDataURL.path)
        let coreMLDataSize = (coreMLDataAttrs[.size] as? NSNumber)?.int64Value ?? 0
        guard coreMLDataSize > 0 else {
            throw ModelManagerError.invalidCompiledBundle(bundle: bundleName, reason: "coremldata.bin is empty.")
        }

        let milURL = bundleURL.appendingPathComponent("model.mil")
        guard fm.fileExists(atPath: milURL.path) else {
            throw ModelManagerError.invalidCompiledBundle(bundle: bundleName, reason: "Missing model.mil.")
        }
        let milHandle = try FileHandle(forReadingFrom: milURL)
        defer { try? milHandle.close() }
        let fileSize = try milHandle.seekToEnd()
        guard fileSize > 0 else {
            throw ModelManagerError.invalidCompiledBundle(bundle: bundleName, reason: "model.mil is empty.")
        }
        let tailLength = min(fileSize, 64)
        try milHandle.seek(toOffset: fileSize - tailLength)
        let tailData = try milHandle.readToEnd() ?? Data()
        let tailString = String(decoding: tailData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard tailString.hasSuffix("}") else {
            throw ModelManagerError.invalidCompiledBundle(
                bundle: bundleName,
                reason: "model.mil does not end with closing '}'."
            )
        }

        if let enumerator = fm.enumerator(at: bundleURL, includingPropertiesForKeys: nil) {
            for case let itemURL as URL in enumerator {
                if itemURL.pathExtension == "partial" || itemURL.pathExtension == "etag" {
                    throw ModelManagerError.invalidCompiledBundle(
                        bundle: bundleName,
                        reason: "Found leftover staging file \(itemURL.lastPathComponent)."
                    )
                }
            }
        }
    }

    /// Streams a file in 1 MB chunks and verifies either `SHA256` (LFS) or Git blob `SHA1` (non-LFS).
    public nonisolated static func verifyFileChecksum(
        at fileURL: URL,
        expectedSize: Int64,
        checksum: ModelChecksum
    ) throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        let chunkSize = 1_048_576
        let fileName = fileURL.lastPathComponent

        switch checksum {
        case let .sha256(expectedHex):
            var hasher = SHA256()
            while true {
                let chunk = try handle.read(upToCount: chunkSize) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            let actualHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard actualHex.caseInsensitiveCompare(expectedHex) == .orderedSame else {
                throw ModelManagerError.checksumMismatch(file: fileName, expected: expectedHex, actual: actualHex)
            }

        case let .gitBlobSHA1(expectedHex):
            var hasher = Insecure.SHA1()
            let header = Data("blob \(expectedSize)\0".utf8)
            hasher.update(data: header)
            while true {
                let chunk = try handle.read(upToCount: chunkSize) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            let actualHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard actualHex.caseInsensitiveCompare(expectedHex) == .orderedSame else {
                throw ModelManagerError.checksumMismatch(file: fileName, expected: expectedHex, actual: actualHex)
            }
        }
    }

    private nonisolated static func promoteStagedDirectory(_ stagingDir: URL, to finalDir: URL) throws {
        let fm = FileManager.default
        let markerURL = stagingDir.appendingPathComponent(verifiedMarkerFileName)
        try Data("verified\n".utf8).write(to: markerURL, options: .atomic)

        let parentDir = finalDir.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        if fm.fileExists(atPath: finalDir.path) {
            _ = try fm.replaceItemAt(finalDir, withItemAt: stagingDir)
        } else {
            try fm.moveItem(at: stagingDir, to: finalDir)
        }
    }

    private nonisolated static func downloadFileWithResume(
        _ file: ModelFileSpec,
        from url: URL,
        into stagingRoot: URL,
        session: URLSession,
        onProgress: @Sendable (Int64) -> Void
    ) async throws {
        let fm = FileManager.default
        let destinationURL = stagingRoot.appendingPathComponent(file.relativePath)
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let partialURL = destinationURL.appendingPathExtension("partial")
        let etagURL = destinationURL.appendingPathExtension("etag")

        var existingBytes: Int64 = 0
        if fm.fileExists(atPath: partialURL.path) {
            let attrs = try fm.attributesOfItem(atPath: partialURL.path)
            existingBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            if existingBytes > file.sizeBytes {
                try? fm.removeItem(at: partialURL)
                try? fm.removeItem(at: etagURL)
                existingBytes = 0
            }
        }

        if existingBytes == file.sizeBytes {
            try fm.moveItem(at: partialURL, to: destinationURL)
            try? fm.removeItem(at: etagURL)
            onProgress(file.sizeBytes)
            return
        }

        var request = URLRequest(url: url)
        if existingBytes > 0 {
            request.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
            if let etag = try? String(contentsOf: etagURL, encoding: .utf8), !etag.isEmpty {
                request.setValue(etag, forHTTPHeaderField: "If-Range")
            }
        }

        let (asyncBytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ModelManagerError.downloadFailed(file: file.relativePath, reason: "Non-HTTP response.")
        }

        if let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           contentType.contains("text/html") {
            throw ModelManagerError.htmlResponseReceived(file: file.relativePath)
        }

        let isResumedPartial: Bool
        switch httpResponse.statusCode {
        case 200:
            isResumedPartial = false
            existingBytes = 0
            try? fm.removeItem(at: partialURL)
            fm.createFile(atPath: partialURL.path, contents: nil)
        case 206:
            isResumedPartial = true
        default:
            throw ModelManagerError.invalidHTTPStatus(file: file.relativePath, statusCode: httpResponse.statusCode)
        }

        if let etag = httpResponse.value(forHTTPHeaderField: "ETag") {
            try? etag.write(to: etagURL, atomically: true, encoding: .utf8)
        }

        let handle = try FileHandle(forWritingTo: partialURL)
        defer { try? handle.close() }
        if isResumedPartial {
            try handle.seekToEnd()
        }

        var writtenBytes = existingBytes
        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var checkedLeadingBytes = isResumedPartial

        for try await byte in asyncBytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 65_536 {
                if !checkedLeadingBytes {
                    checkedLeadingBytes = true
                    if looksLikeHTML(buffer) {
                        throw ModelManagerError.htmlResponseReceived(file: file.relativePath)
                    }
                }
                try handle.write(contentsOf: buffer)
                writtenBytes += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                onProgress(writtenBytes)
            }
        }

        if !buffer.isEmpty {
            if !checkedLeadingBytes, looksLikeHTML(buffer) {
                throw ModelManagerError.htmlResponseReceived(file: file.relativePath)
            }
            try handle.write(contentsOf: buffer)
            writtenBytes += Int64(buffer.count)
            onProgress(writtenBytes)
        }

        try handle.synchronize()
        try handle.close()

        guard writtenBytes == file.sizeBytes else {
            throw ModelManagerError.fileSizeMismatch(
                file: file.relativePath,
                expected: file.sizeBytes,
                actual: writtenBytes
            )
        }

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: partialURL, to: destinationURL)
        try? fm.removeItem(at: etagURL)
    }

    private nonisolated static func looksLikeHTML(_ data: Data) -> Bool {
        let prefix = String(decoding: data.prefix(64), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html")
    }
}
