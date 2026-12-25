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
        var components = URLComponents()
        components.scheme = "https"
        components.host = "huggingface.co"
        components.path = "/\(repository)/resolve/\(revision)/\(file.relativePath)"
        return components.url ?? URL(fileURLWithPath: "/\(repository)/resolve/\(revision)/\(file.relativePath)")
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
    case unknownModel(id: String)
    case unsupportedOnCurrentOS(modelName: String, minimumMacOS: Int)
    case cannotDeleteActiveModel(id: String)
    case modelNotInstalled(id: String)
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
        case let .unknownModel(id):
            return "Unknown speech model: \(id)."
        case let .unsupportedOnCurrentOS(modelName, minimumMacOS):
            return "\(modelName) requires macOS \(minimumMacOS) or later."
        case let .cannotDeleteActiveModel(id):
            return "Cannot delete the active speech model (\(id)). Switch to another model first."
        case let .modelNotInstalled(id):
            return "Speech model \(id) is not installed yet."
        case .cancelled:
            return "Model download was cancelled."
        }
    }
}

// MARK: - Selectable ASR Model Catalog

/// User-facing catalog entry describing a selectable local speech recognition model.
public struct ASRModelChoice: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let technicalName: String
    public let shortDescription: String
    public let languagesSummary: String
    public let badge: String
    public let minimumMacOSMajorVersion: Int
    public let recommendedMinimumMemoryGB: Int
    public let manifest: ModelManifest

    public init(
        id: String,
        displayName: String,
        technicalName: String,
        shortDescription: String,
        languagesSummary: String,
        badge: String,
        minimumMacOSMajorVersion: Int,
        recommendedMinimumMemoryGB: Int,
        manifest: ModelManifest
    ) {
        self.id = id
        self.displayName = displayName
        self.technicalName = technicalName
        self.shortDescription = shortDescription
        self.languagesSummary = languagesSummary
        self.badge = badge
        self.minimumMacOSMajorVersion = minimumMacOSMajorVersion
        self.recommendedMinimumMemoryGB = recommendedMinimumMemoryGB
        self.manifest = manifest
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    public var sizeBytes: Int64 {
        manifest.totalSizeBytes
    }

    public var sizeMB: Int {
        Int((Double(manifest.totalSizeBytes) / 1_000_000.0).rounded())
    }

    public var formattedSize: String {
        "\(sizeMB) MB"
    }

    public var isSupportedOnCurrentMac: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= minimumMacOSMajorVersion
    }

    public static let ultra = ASRModelChoice(
        id: ModelManifest.parakeetUltra.id,
        displayName: "Ultra Accurate",
        technicalName: "Parakeet Ultra",
        shortDescription: "Best overall accuracy for English and European languages.",
        languagesSummary: "25 European languages",
        badge: "Best Accuracy",
        minimumMacOSMajorVersion: 14,
        recommendedMinimumMemoryGB: 16,
        manifest: .parakeetUltra
    )

    public static let fastEnglish = ASRModelChoice(
        id: ModelManifest.parakeetV2.id,
        displayName: "Fast English",
        technicalName: "Parakeet 0.6B v2",
        shortDescription: "Quick and accurate dictation tuned specifically for English.",
        languagesSummary: "English",
        badge: "Fast",
        minimumMacOSMajorVersion: 14,
        recommendedMinimumMemoryGB: 8,
        manifest: .parakeetV2
    )

    public static let multilingual = ASRModelChoice(
        id: ModelManifest.parakeetV3.id,
        displayName: "Multilingual",
        technicalName: "Parakeet 0.6B v3",
        shortDescription: "Automatic language detection across 25 European languages.",
        languagesSummary: "25 European languages",
        badge: "Multilingual",
        minimumMacOSMajorVersion: 14,
        recommendedMinimumMemoryGB: 8,
        manifest: .parakeetV3
    )

    public static let compactMultilingual = ASRModelChoice(
        id: ModelManifest.parakeetRedux.id,
        displayName: "Compact Multilingual",
        technicalName: "Parakeet Redux",
        shortDescription: "Smallest download with 25-language support. Great for saving space.",
        languagesSummary: "25 European languages",
        badge: "Smallest",
        minimumMacOSMajorVersion: 15,
        recommendedMinimumMemoryGB: 8,
        manifest: .parakeetRedux
    )

    public static let lightningLite = ASRModelChoice(
        id: ModelManifest.parakeetTdtCtc110m.id,
        displayName: "Lightning Lite",
        technicalName: "Parakeet 110M",
        shortDescription: "Lightweight English model for instant response on older or busy Macs.",
        languagesSummary: "English",
        badge: "Ultra Fast",
        minimumMacOSMajorVersion: 14,
        recommendedMinimumMemoryGB: 8,
        manifest: .parakeetTdtCtc110m
    )

    public static let phonon25 = ASRModelChoice(
        id: ModelManifest.phonon25.id,
        displayName: "Phonon 2.5 (ANE)",
        technicalName: "Phonon 2.5 Multilingual",
        shortDescription: "High-accuracy multilingual model optimized for the Apple Neural Engine.",
        languagesSummary: "25 European languages",
        badge: "New · ANE",
        minimumMacOSMajorVersion: 15,
        recommendedMinimumMemoryGB: 8,
        manifest: .phonon25
    )

    public static let allChoices: [ASRModelChoice] = [
        .ultra,
        .phonon25,
        .fastEnglish,
        .multilingual,
        .compactMultilingual,
        .lightningLite
    ]

    public static let defaultChoice: ASRModelChoice = .ultra

    public static func choice(for id: String) -> ASRModelChoice? {
        allChoices.first { $0.id == id }
    }

    /// Returns the recommended model ID for the given hardware memory and macOS version.
    public static func recommendedModelID(
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        macOSMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> String {
        let fifteenGiB: UInt64 = 15 * 1_073_741_824
        if physicalMemoryBytes >= fifteenGiB {
            return ultra.id
        }
        if macOSMajorVersion >= compactMultilingual.minimumMacOSMajorVersion {
            return compactMultilingual.id
        }
        return fastEnglish.id
    }
}

// MARK: - Pinned Manifests

extension ModelManifest {
    /// Pinned Phonon 2.5 Multilingual CoreML manifest (`ferdinandl007/phonon-2.5-ane-coreml`).
    public static let phonon25 = ModelManifest(
        id: "phonon-2.5-ane-coreml",
        repository: "ferdinandl007/phonon-2.5-ane-coreml",
        revision: "4d5f810d67bedd1dd7053bf0a5c23ebb96ee4028",
        files: [
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("5b2525c711f8783b795b9f27224a49145c434ce09b95a344ef5b6aecc15ea08e")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/coremldata.bin",
                sizeBytes: 554,
                checksum: .sha256("a9a6b4564de276924dd979a0428a898d9ff7333866e59210043fffb436c0b354")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/model.mil",
                sizeBytes: 13106,
                checksum: .gitBlobSHA1("d9ad011f9643656b80a9d1493ce347ef7afed206")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/weights/weight.bin",
                sizeBytes: 23604992,
                checksum: .sha256("05181616ed1af70b2aad0463d08d1d73a245af4ccb6159df79994f28c135d9d6")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("5812eb31d490f9d410534f980670ae801fba4d6e5ecacc8b37e6379871f7c851")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/coremldata.bin",
                sizeBytes: 542,
                checksum: .sha256("a7ddf1f4460ad25300a5e195af40c1c96f8aa6ef4ccd55bd9075c9bf72fbd428")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/model.mil",
                sizeBytes: 1060999,
                checksum: .gitBlobSHA1("503598c6d941915a04d4cce60d7ae47ef3eac2db")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/weights/weight.bin",
                sizeBytes: 320127488,
                checksum: .sha256("6c9789b02f98ae93203b780725c71d82dc67199e50eaedbc2ce15f9bd8a92dbe")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("3458cd1aa9d45e6585a226bfc551ac546b4c92b95af9931134ba034a74ea8665")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/coremldata.bin",
                sizeBytes: 586,
                checksum: .sha256("5cdf3d930943ad5eb2021bd2382a73eaa1626e9cc64d54474e7711afca5d9679")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/model.mil",
                sizeBytes: 11773,
                checksum: .gitBlobSHA1("0a1945335dc6ddd1bf37bc412475c2327fc04238")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/weights/weight.bin",
                sizeBytes: 12642764,
                checksum: .sha256("5f922e335bc57174645fd6ede581395f1ae846f7227898301b5a1a7585f4ab45")
            ),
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
                sizeBytes: 2841,
                checksum: .gitBlobSHA1("06162c58cf2f5343a0e60f36f843bcdf3cc58527")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/model.mil",
                sizeBytes: 28181,
                checksum: .gitBlobSHA1("f987e2479228436c49189aa47edb376db74dcff5")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/weights/weight.bin",
                sizeBytes: 491072,
                checksum: .sha256("129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea")
            ),
            ModelFileSpec(
                relativePath: "parakeet_vocab.json",
                sizeBytes: 143080,
                checksum: .gitBlobSHA1("35808bc2ec37f995050956dd92de791a8ca3eeeb")
            )
        ],
        requiredCompiledBundles: [
            "Preprocessor.mlmodelc",
            "Encoder.mlmodelc",
            "Decoder.mlmodelc",
            "JointDecisionv3.mlmodelc"
        ]
    )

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

    /// Pinned Parakeet TDT 0.6B v2 CoreML manifest (`FluidInference/parakeet-tdt-0.6b-v2-coreml`).
    public static let parakeetV2 = ModelManifest(
        id: "parakeet-tdt-0.6b-v2-coreml",
        repository: "FluidInference/parakeet-tdt-0.6b-v2-coreml",
        revision: "ee09c569f73759e6d44c9bd16766f477b2b36d39",
        files: [
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("46de1a6fe2e49d19a2125bc91acf020df7f2aea84ba821532aade8427a440b05")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/coremldata.bin",
                sizeBytes: 554,
                checksum: .sha256("d200ca07694a347f6d02a3886a062ae839831e094e443222f2e48a14945966a8")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/metadata.json",
                sizeBytes: 3_427,
                checksum: .gitBlobSHA1("e3a08d21a5d1577db2bedd1749ea0ddae5d21b73")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/model.mil",
                sizeBytes: 13_106,
                checksum: .gitBlobSHA1("167cc9db34dd7828e0e61eab40d6a09f8a234d30")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/weights/weight.bin",
                sizeBytes: 14_429_952,
                checksum: .sha256("27d26890221d82322c1092fd99d7b40578e435d5cf4b83c887c42603caf97aba")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/coremldata.bin",
                sizeBytes: 485,
                checksum: .sha256("4def7aa848599ad0e17a8b9a982edcdbf33cf92e1f4b798de32e2ca0bc74b030")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/metadata.json",
                sizeBytes: 2_926,
                checksum: .gitBlobSHA1("c87f9eb24e76b8e518dc1fbead46c8c0029d3925")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/model.mil",
                sizeBytes: 959_769,
                checksum: .gitBlobSHA1("93d1301ccde7c2ca447af6c01ab05bfda5a5dd2c")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/weights/weight.bin",
                sizeBytes: 445_187_200,
                checksum: .sha256("4adc7ad44f9d05e1bffeb2b06d3bb02861a5c7602dff63a6b494aed3bf8a6c3e")
            ),
            ModelFileSpec(
                relativePath: "JointDecision.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("f1183ba213bb94a918c8d2cad19ab045320618f97f6ca662245b3936d7b090f7")
            ),
            ModelFileSpec(
                relativePath: "JointDecision.mlmodelc/coremldata.bin",
                sizeBytes: 534,
                checksum: .sha256("e2c6752f1c8cf2d3f6f26ec93195c9bfa759ad59edf9f806696a138154f96f11")
            ),
            ModelFileSpec(
                relativePath: "JointDecision.mlmodelc/metadata.json",
                sizeBytes: 2_936,
                checksum: .gitBlobSHA1("db3b2bc33cfda6f7cd1073d21182446180e53f94")
            ),
            ModelFileSpec(
                relativePath: "JointDecision.mlmodelc/model.mil",
                sizeBytes: 9_722,
                checksum: .gitBlobSHA1("339c35b303b074de7fe047bb099311a4cc08cf53")
            ),
            ModelFileSpec(
                relativePath: "JointDecision.mlmodelc/weights/weight.bin",
                sizeBytes: 3_453_388,
                checksum: .sha256("ca22a65903a05e64137677da608077578a8606090a598abf4875fa6199aaa19d")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("03ab3c1327a054c54c07a40325db967ec574f2c91dcc8192bfa44aa561bcf2d8")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/coremldata.bin",
                sizeBytes: 494,
                checksum: .sha256("d88ea1fc349459c9e100d6a96688c5b29a1f0d865f544be103001724b986b6d6")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/metadata.json",
                sizeBytes: 2_974,
                checksum: .gitBlobSHA1("887f7d4adc6d7f933686f7b984e23a47b45f57e3")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/model.mil",
                sizeBytes: 27_166,
                checksum: .gitBlobSHA1("e94cce4bc7fbf55e55788449bf067ffe09a5ca91")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/weights/weight.bin",
                sizeBytes: 298_880,
                checksum: .sha256("a5f7df6c7f47147ae9486fe18cc7792f9a44d093ec3c6a11e91ef2dc363c48dc")
            ),
            ModelFileSpec(
                relativePath: "parakeet_vocab.json",
                sizeBytes: 18_762,
                checksum: .gitBlobSHA1("a111d3bd29d44781c4588447c3eac1ea549cb1f1")
            )
        ],
        requiredCompiledBundles: [
            "Preprocessor.mlmodelc",
            "Encoder.mlmodelc",
            "Decoder.mlmodelc",
            "JointDecision.mlmodelc"
        ]
    )

    /// Pinned Parakeet TDT 0.6B v3 CoreML manifest (`FluidInference/parakeet-tdt-0.6b-v3-coreml`).
    public static let parakeetV3 = ModelManifest(
        id: "parakeet-tdt-0.6b-v3-coreml",
        repository: "FluidInference/parakeet-tdt-0.6b-v3-coreml",
        revision: "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe",
        files: [
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("4238c4e81ecd0dc94bd7dfbb60f7e2cc824107c1ffe0387b8607b72833dba350")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/coremldata.bin",
                sizeBytes: 554,
                checksum: .sha256("18647af085d87bd8f3121c8a9b4d4564c1ede038dab63d295b4e745cf2d7fb99")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/metadata.json",
                sizeBytes: 3_427,
                checksum: .gitBlobSHA1("781350d40ed83511afc3bc31a804e6a543e69d04")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/model.mil",
                sizeBytes: 13_110,
                checksum: .gitBlobSHA1("95328ba81ca8dceb16c039e62f1a7d447ede43c2")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/weights/weight.bin",
                sizeBytes: 23_604_992,
                checksum: .sha256("48adf0f0d47c406c8253d4f7fef967436a39da14f5a65e66d5a4b407be355d41")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/coremldata.bin",
                sizeBytes: 485,
                checksum: .sha256("d48034a167a82e88fc3df64f60af963ab3983538271175b8319e7d5720a0fb86")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/metadata.json",
                sizeBytes: 2_921,
                checksum: .gitBlobSHA1("aecde9a8c4ff70c5b5d227a079650fcf5033caee")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/model.mil",
                sizeBytes: 959_769,
                checksum: .gitBlobSHA1("93d1301ccde7c2ca447af6c01ab05bfda5a5dd2c")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/weights/weight.bin",
                sizeBytes: 445_187_200,
                checksum: .sha256("e2020f323703477a5b21d7c2d282c403e371afb5962e79877e3033e73ba6f421")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("26def4bf73dd56d29dee21c8ef97cb8969e62f6120ed1adc91e46828e2737b6c")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/coremldata.bin",
                sizeBytes: 521,
                checksum: .sha256("f5fc08b741400f0088492c9e839418b1e18522f19cba28d361dd030c5f398342")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/metadata.json",
                sizeBytes: 3_453,
                checksum: .gitBlobSHA1("0461ef9e55ba8e8ba0d2cb33b6e1a031b0d481d7")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/model.mil",
                sizeBytes: 11_775,
                checksum: .gitBlobSHA1("0a80fde4b1ec61093a03fc0fc3431172db34a4d2")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/weights/weight.bin",
                sizeBytes: 12_642_764,
                checksum: .sha256("4e0e63d840032f7f07ddb1d64446051166281e5491bf22da8a945c41f6eedb3e")
            ),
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

    /// Pinned Parakeet Redux CoreML manifest (`FluidInference/parakeet-redux-coreml`, macOS 15+).
    public static let parakeetRedux = ModelManifest(
        id: "parakeet-redux-coreml",
        repository: "FluidInference/parakeet-redux-coreml",
        revision: "8c5ef97a29cd120dc76b354b3f22b7fec3b486f9",
        files: [
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("7f24e7248d57024c6f1c5a2ea306f4a6a89db45a363218523bb6410c4b1aecf0")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/coremldata.bin",
                sizeBytes: 560,
                checksum: .sha256("422da51d983e93a3e48cd6d46a17d6c32844452414c8e242fb0caaca2b8af5ed")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/model.mil",
                sizeBytes: 13_110,
                checksum: .gitBlobSHA1("36dcd5cbb71d13f42a177427ddbab7539e0d167e")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/weights/weight.bin",
                sizeBytes: 23_604_992,
                checksum: .sha256("6c6c88c23ee5492a6b229e8cc636ddadb2b01ae0dd559d9cb63123bebf507d77")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("7862e972e09315df099d4bfd320743bf106acbf7fe4343317f9de45b0635d7b7")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/coremldata.bin",
                sizeBytes: 506,
                checksum: .sha256("ca0b212fe3c06c3ccd35e508fa61e4dfaad19dd0c55b82e4f5bf8711e7758fd9")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/model.mil",
                sizeBytes: 965_906,
                checksum: .gitBlobSHA1("8328897b1fce282401724875571b75b6c542c4ed")
            ),
            ModelFileSpec(
                relativePath: "Encoder.mlmodelc/weights/weight.bin",
                sizeBytes: 182_389_312,
                checksum: .sha256("adbb5550dc6488717d3a1407b53122fbdb1af5e99c330ee20f8d8cfd9ec49252")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("fc857a756b8c9c9f31aa9e1062766cc0a82ac035ef369d6e1cbe97184921479c")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/coremldata.bin",
                sizeBytes: 592,
                checksum: .sha256("611ea653e2adede7cc1cfe70da36296844f97e95e2c7dd961d45230e5599389d")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/model.mil",
                sizeBytes: 11_777,
                checksum: .gitBlobSHA1("be552d46f98f9dc9b242b0d1659833db60aa3f83")
            ),
            ModelFileSpec(
                relativePath: "JointDecisionv3.mlmodelc/weights/weight.bin",
                sizeBytes: 12_642_764,
                checksum: .sha256("73b0288acd115fc4c36038f66b6cbf49233182488febf5d8c787bea4009535f7")
            ),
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

    /// Pinned Parakeet TDT-CTC 110M CoreML manifest (`FluidInference/parakeet-tdt-ctc-110m-coreml`).
    public static let parakeetTdtCtc110m = ModelManifest(
        id: "parakeet-tdt-ctc-110m-coreml",
        repository: "FluidInference/parakeet-tdt-ctc-110m-coreml",
        revision: "9bc92ead6e8f17eca92a869fd578ae76842b82ba",
        files: [
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("dc7174d25586869ffb33e6c519cfcc882bf04b2f0e527b8b84a38fe4d469f618")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/coremldata.bin",
                sizeBytes: 562,
                checksum: .sha256("407846e00c895ee447ee5795eb61c0437b4d5ed8ae33e603173fb3f79d871151")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/metadata.json",
                sizeBytes: 3_418,
                checksum: .gitBlobSHA1("4a1e3214f0e8de4f3005308f16e418baca66da2e")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/model.mil",
                sizeBytes: 8_765,
                checksum: .gitBlobSHA1("46ca9b7190850a2cfaddf42e75a3b09d87fc4d93")
            ),
            ModelFileSpec(
                relativePath: "Decoder.mlmodelc/weights/weight.bin",
                sizeBytes: 7_871_040,
                checksum: .sha256("dd90b58597ee2c172c672dffe13b1110898ba07394c1a15efc96cc8c6b18411b")
            ),
            ModelFileSpec(
                relativePath: "JointDecision.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("42f7757cc6603cf025dd490169edef879c355b62a178243e1ca4d538e762af2f")
            ),
            ModelFileSpec(
                relativePath: "JointDecision.mlmodelc/coremldata.bin",
                sizeBytes: 583,
                checksum: .sha256("9ef957d12add316f594b2e8766202ce2b06341e3e5ebaea35b9ff2c3d7a0f4f7")
            ),
            ModelFileSpec(
                relativePath: "JointDecision.mlmodelc/metadata.json",
                sizeBytes: 3_565,
                checksum: .gitBlobSHA1("b4a2ee0c86c739e5870bca7460d3a149cb5d3052")
            ),
            ModelFileSpec(
                relativePath: "JointDecision.mlmodelc/model.mil",
                sizeBytes: 11_768,
                checksum: .gitBlobSHA1("a3b0779526598d4746b5077dbc292a01607c9167")
            ),
            ModelFileSpec(
                relativePath: "JointDecision.mlmodelc/weights/weight.bin",
                sizeBytes: 2_798_028,
                checksum: .sha256("b3f771cb65b190f1873e39629676ed79b65a8361522f451b37bdba8b1106e6ff")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/analytics/coremldata.bin",
                sizeBytes: 243,
                checksum: .sha256("d813d089b82b1edfdc558d902d91421c527c2db4ba85e36c4a611ea99eba8248")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/coremldata.bin",
                sizeBytes: 499,
                checksum: .sha256("69e29c6cf43349318661a4aaade4bc0cc124a5780582d283614056cc76eb2907")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/metadata.json",
                sizeBytes: 3_133,
                checksum: .gitBlobSHA1("47215cd8487ce51c42a381cdb400a4fb35e8931c")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/model.mil",
                sizeBytes: 794_623,
                checksum: .gitBlobSHA1("ed1709df625b9a060c06196351e46b9f53a04281")
            ),
            ModelFileSpec(
                relativePath: "Preprocessor.mlmodelc/weights/weight.bin",
                sizeBytes: 215_951_360,
                checksum: .sha256("a1c90b88b52667ee4f349b39994003cc2a9fb1b12c310752399d90c880286a7b")
            ),
            ModelFileSpec(
                relativePath: "parakeet_vocab.json",
                sizeBytes: 18_136,
                checksum: .gitBlobSHA1("1049059d27ede5bb7f856ab9019dd5dc343801bc")
            )
        ],
        requiredCompiledBundles: [
            "Preprocessor.mlmodelc",
            "Decoder.mlmodelc",
            "JointDecision.mlmodelc"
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
    public static let selectedModelDefaultsKey = "hush.models.selectedASRModelID"

    public private(set) var state: ModelManagerState = .idle
    public private(set) var selectedModelID: String
    public private(set) var installedModelIDs: Set<String> = []
    public private(set) var downloadingModelID: String?
    public private(set) var modelDownloadProgress: [String: Double] = [:]
    public private(set) var activeDownloadError: String?

    public let modelsRootDirectory: URL
    public let catalog: [ASRModelChoice]
    public let vadManifest: ModelManifest

    @ObservationIgnored
    private let userDefaults: UserDefaults
    @ObservationIgnored
    private let customManifestOverride: ModelManifest?
    @ObservationIgnored
    private let session: URLSession
    @ObservationIgnored
    private var activeDownloadTask: Task<Void, Error>?
    @ObservationIgnored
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
        asrManifest: ModelManifest? = nil,
        vadManifest: ModelManifest = .sileroVAD,
        catalog: [ASRModelChoice] = ASRModelChoice.allChoices,
        session: URLSession? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        self.modelsRootDirectory = modelsRootDirectory
        self.catalog = catalog
        self.vadManifest = vadManifest
        self.userDefaults = userDefaults

        if let asrManifest {
            if catalog.contains(where: { $0.id == asrManifest.id }) {
                self.customManifestOverride = nil
                self.selectedModelID = asrManifest.id
            } else {
                self.customManifestOverride = asrManifest
                self.selectedModelID = asrManifest.id
            }
        } else {
            self.customManifestOverride = nil
            let savedID = userDefaults.string(forKey: Self.selectedModelDefaultsKey)
            if let savedID, let choice = catalog.first(where: { $0.id == savedID }), choice.isSupportedOnCurrentMac {
                self.selectedModelID = savedID
            } else {
                self.selectedModelID = catalog.first(where: { $0.id == ASRModelChoice.defaultChoice.id })?.id
                    ?? catalog.first?.id
                    ?? ModelManifest.parakeetUltra.id
            }
        }

        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 3_600
            config.waitsForConnectivity = true
            self.session = URLSession(configuration: config)
        }

        refreshInstalledModels()
    }

    public var asrManifest: ModelManifest {
        manifest(forModelID: selectedModelID) ?? customManifestOverride ?? .parakeetUltra
    }

    public var selectedModel: ASRModelChoice {
        catalog.first(where: { $0.id == selectedModelID }) ?? .defaultChoice
    }

    public var recommendedModelID: String {
        ASRModelChoice.recommendedModelID()
    }

    public func isRecommended(_ choice: ASRModelChoice) -> Bool {
        choice.id == recommendedModelID
    }

    public func isInstalled(_ id: String) -> Bool {
        installedModelIDs.contains(id)
    }

    public func manifest(forModelID id: String) -> ModelManifest? {
        if let choice = catalog.first(where: { $0.id == id }) {
            return choice.manifest
        }
        if let override = customManifestOverride, override.id == id {
            return override
        }
        return nil
    }

    public func directory(forModelID id: String) -> URL? {
        guard let manifest = manifest(forModelID: id) else { return nil }
        return directory(for: manifest)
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

    /// Scans `modelsRootDirectory` and updates `installedModelIDs` for all verified catalog models.
    public func refreshInstalledModels() {
        var installed: Set<String> = []
        for choice in catalog {
            if Self.isManifestVerifiedOnDisk(choice.manifest, at: directory(for: choice.manifest)) {
                installed.insert(choice.id)
            }
        }
        if let override = customManifestOverride,
           Self.isManifestVerifiedOnDisk(override, at: directory(for: override)) {
            installed.insert(override.id)
        }
        installedModelIDs = installed
    }

    /// Persists the active ASR model selection and refreshes `state` based on local disk availability.
    public func selectModel(_ id: String) throws {
        guard let choice = catalog.first(where: { $0.id == id }) else {
            throw ModelManagerError.unknownModel(id: id)
        }
        guard choice.isSupportedOnCurrentMac else {
            throw ModelManagerError.unsupportedOnCurrentOS(
                modelName: choice.displayName,
                minimumMacOS: choice.minimumMacOSMajorVersion
            )
        }

        selectedModelID = choice.id
        userDefaults.set(choice.id, forKey: Self.selectedModelDefaultsKey)
        refreshInstalledModels()

        if downloadingModelID == nil {
            let asrDir = directory(for: choice.manifest)
            let asrReady = Self.isManifestVerifiedOnDisk(choice.manifest, at: asrDir)
            let vadReady = Self.isManifestVerifiedOnDisk(vadManifest, at: vadModelDirectory)
            if asrReady && vadReady {
                state = .ready(asrDirectory: asrDir, vadModelDirectory: vadModelDirectory)
            } else {
                state = .idle
            }
        }
    }

    /// Checks whether the currently selected ASR model and Silero VAD are present and verified on disk.
    public func checkLocalAvailability() -> Bool {
        state = .checking
        refreshInstalledModels()
        let asrReady = Self.isManifestVerifiedOnDisk(asrManifest, at: asrModelDirectory)
        let vadReady = Self.isManifestVerifiedOnDisk(vadManifest, at: vadModelDirectory)
        if asrReady && vadReady {
            state = .ready(asrDirectory: asrModelDirectory, vadModelDirectory: vadModelDirectory)
            return true
        }
        state = .idle
        return false
    }

    /// Downloads (with resume) and verifies the currently selected ASR model plus Silero VAD.
    public func ensureModelsAvailable() async throws {
        if checkLocalAvailability() {
            return
        }
        try await installModel(selectedModelID)
    }

    /// Downloads (with resume) and verifies a specific catalog ASR model (plus Silero VAD if missing).
    /// Only call this in response to an explicit user download action.
    public func installModel(_ id: String) async throws {
        guard let targetManifest = manifest(forModelID: id) else {
            throw ModelManagerError.unknownModel(id: id)
        }
        if let choice = catalog.first(where: { $0.id == id }), !choice.isSupportedOnCurrentMac {
            throw ModelManagerError.unsupportedOnCurrentOS(
                modelName: choice.displayName,
                minimumMacOS: choice.minimumMacOSMajorVersion
            )
        }

        let targetDir = directory(for: targetManifest)
        let targetReady = Self.isManifestVerifiedOnDisk(targetManifest, at: targetDir)
        let vadReady = Self.isManifestVerifiedOnDisk(vadManifest, at: vadModelDirectory)
        if targetReady && vadReady {
            refreshInstalledModels()
            if id == selectedModelID {
                state = .ready(asrDirectory: targetDir, vadModelDirectory: vadModelDirectory)
            }
            return
        }

        let priorTask = activeDownloadTask
        cancelDownload()

        let downloadID = UUID()
        activeDownloadID = downloadID
        downloadingModelID = id
        modelDownloadProgress[id] = 0.0
        activeDownloadError = nil
        state = .downloading(progress: 0.0, currentFile: targetManifest.id)

        if let priorTask {
            _ = try? await priorTask.value
            guard activeDownloadID == downloadID else {
                throw CancellationError()
            }
        }

        let root = modelsRootDirectory
        let vad = vadManifest
        let urlSession = session

        let updateProgress: @Sendable (Double, String) -> Void = { [weak self] progress, fileName in
            Task { @MainActor [weak self] in
                guard let self, self.activeDownloadID == downloadID else { return }
                self.modelDownloadProgress[id] = progress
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

            let manifests = [vad, targetManifest]
            let totalBytes = manifests.reduce(Int64(0)) { $0 + $1.totalSizeBytes }
            let existingBytes = manifests.reduce(Int64(0)) { acc, manifest in
                let manifestDir = root
                    .appendingPathComponent(manifest.id, isDirectory: true)
                    .appendingPathComponent(manifest.revision, isDirectory: true)
                return acc + (Self.isManifestVerifiedOnDisk(manifest, at: manifestDir) ? manifest.totalSizeBytes : 0)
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
                    "\(manifest.id)-\(manifest.revision)",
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
                } catch let err as ModelManagerError {
                    switch err {
                    case .checksumMismatch, .invalidCompiledBundle, .fileSizeMismatch:
                        // Remove corrupted staged artifacts so the next retry starts clean.
                        try? FileManager.default.removeItem(at: stagingDir)
                    default:
                        break
                    }
                    throw err
                }
            }
        }

        activeDownloadTask = task
        do {
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            if activeDownloadID == downloadID {
                activeDownloadID = nil
                activeDownloadTask = nil
                downloadingModelID = nil
                modelDownloadProgress.removeValue(forKey: id)
                refreshInstalledModels()
                let selectedDir = asrModelDirectory
                if Self.isManifestVerifiedOnDisk(asrManifest, at: selectedDir),
                   Self.isManifestVerifiedOnDisk(vadManifest, at: vadModelDirectory) {
                    state = .ready(
                        asrDirectory: selectedDir,
                        vadModelDirectory: vadModelDirectory
                    )
                } else {
                    state = .idle
                }
            }
        } catch is CancellationError {
            if activeDownloadID == downloadID {
                activeDownloadID = nil
                activeDownloadTask = nil
                downloadingModelID = nil
                modelDownloadProgress.removeValue(forKey: id)
                state = .idle
            }
            throw CancellationError()
        } catch {
            if activeDownloadID == downloadID {
                activeDownloadID = nil
                activeDownloadTask = nil
                downloadingModelID = nil
                modelDownloadProgress.removeValue(forKey: id)
                activeDownloadError = error.localizedDescription
                state = .failed(error.localizedDescription)
            }
            throw error
        }
    }

    public func cancelDownload() {
        let currentID = downloadingModelID
        activeDownloadID = nil
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        downloadingModelID = nil
        if let currentID {
            modelDownloadProgress.removeValue(forKey: currentID)
        }
        if case .downloading = state {
            state = .idle
        } else if case .verifying = state {
            state = .idle
        }
    }

    /// Removes a specific non-active ASR model from disk.
    public func deleteModel(_ id: String) throws {
        guard id != selectedModelID else {
            throw ModelManagerError.cannotDeleteActiveModel(id: id)
        }
        guard manifest(forModelID: id) != nil else {
            throw ModelManagerError.unknownModel(id: id)
        }
        if downloadingModelID == id {
            cancelDownload()
        }
        let modelRoot = modelsRootDirectory.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: modelRoot.path) {
            try fm.removeItem(at: modelRoot)
        }
        refreshInstalledModels()
    }

    /// Removes all downloaded models and staging artifacts under `Hush/Models/`.
    public func deleteModels() throws {
        cancelDownload()
        let fm = FileManager.default
        if fm.fileExists(atPath: modelsRootDirectory.path) {
            try fm.removeItem(at: modelsRootDirectory)
        }
        installedModelIDs.removeAll()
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
            guard existingBytes > 0,
                  let contentRange = httpResponse.value(forHTTPHeaderField: "Content-Range"),
                  Self.isValidContentRange(contentRange, expectedStart: existingBytes) else {
                try? fm.removeItem(at: partialURL)
                try? fm.removeItem(at: etagURL)
                let detail = httpResponse.value(forHTTPHeaderField: "Content-Range") ?? "missing"
                throw ModelManagerError.downloadFailed(
                    file: file.relativePath,
                    reason: "Invalid Content-Range header (\(detail)) on HTTP 206 response."
                )
            }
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

    private nonisolated static func isValidContentRange(_ header: String, expectedStart: Int64) -> Bool {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return false }
        let rest = trimmed.dropFirst(6)
        guard let dashIndex = rest.firstIndex(of: "-") else { return false }
        let startString = rest[..<dashIndex].trimmingCharacters(in: .whitespaces)
        guard let start = Int64(startString) else { return false }
        return start == expectedStart
    }

    private nonisolated static func looksLikeHTML(_ data: Data) -> Bool {
        let prefix = String(decoding: data.prefix(64), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html")
    }
}
