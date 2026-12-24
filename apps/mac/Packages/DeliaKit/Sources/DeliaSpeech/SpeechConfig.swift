// The Mac's reading of `shared/config/speech.json` (docs/specs/speech.md, Settings and defaults): the thread count,
// the chunk cut and the Mac engines' keys; and of `shared/config/models-mac.json`, the rows of each model set, so a set
// counts as present only with every file at its manifest size (docs/specs/models.md R6). The app passes both files'
// bytes from its bundle; tests read the checkout.

import DeliaCore
import Foundation

public enum EngineKind: String, Sendable, CaseIterable {
    case parakeet, gigaam
}

public struct SpeechConfig: Decodable, Sendable {
    public struct Cut: Decodable, Sendable {
        public let quietWindowSeconds: Double
        public let searchSeconds: Double
    }

    public struct Engine: Decodable, Sendable {
        /// The model set in `shared/config/models-mac.json`. Parakeet's comes from its variant.
        public let set: String?
        /// For Parakeet on Core ML, the FluidAudio model version in use: a key of `parakeetVariants` (Mac design 4).
        public let version: String?
        public let maxChunkSeconds: Double
        /// The engine's own floor, where it has one: Parakeet on Core ML rejects audio under 0.3 s.
        public let minDecodeSeconds: Double?

        public init(set: String?, version: String?, maxChunkSeconds: Double, minDecodeSeconds: Double?) {
            self.set = set
            self.version = version
            self.maxChunkSeconds = maxChunkSeconds
            self.minDecodeSeconds = minDecodeSeconds
        }
    }

    /// One Parakeet variant: `v3` (parakeet-tdt-0.6b-v3, the 6-bit palettized encoder) or `ultra` (moondream's
    /// Parakeet Ultra, the int8-linear encoder), each its own model set.
    public struct Variant: Decodable, Sendable {
        public let set: String
    }

    public struct MacEngines: Decodable, Sendable {
        public var parakeet: Engine
        public let parakeetVariants: [String: Variant]
        public let gigaam: Engine
    }

    public struct Engines: Decodable, Sendable {
        public var mac: MacEngines
    }

    public let threads: Int
    public let minDecodeSeconds: Double
    /// R5: how long the last word of a chunk lasts after its last token, at most.
    public let lastWordSeconds: Double
    public let cut: Cut
    /// R13: the set that reads Chinese, and when it is asked.
    public let chinese: ChineseRules
    public var engines: Engines

    public init(json: Data) throws {
        self = try JSONDecoder().decode(SpeechConfig.self, from: json)
    }

    public func engine(_ kind: EngineKind) -> Engine {
        switch kind {
        case .parakeet: engines.mac.parakeet
        case .gigaam: engines.mac.gigaam
        }
    }

    /// The Parakeet variant in use, `engines.mac.parakeet.version`, and its set; `nil` when the version names no
    /// variant.
    public var parakeetVariant: (version: String, set: String)? {
        guard let version = engines.mac.parakeet.version, let variant = engines.mac.parakeetVariants[version] else { return nil }
        return (version, variant.set)
    }

    /// The same config with another Parakeet variant selected, for the gate's comparison of the variants.
    public func withParakeet(version: String) -> SpeechConfig {
        var copy = self
        copy.engines.mac.parakeet = Engine(
            set: nil, version: version, maxChunkSeconds: engines.mac.parakeet.maxChunkSeconds,
            minDecodeSeconds: engines.mac.parakeet.minDecodeSeconds)
        return copy
    }

    /// R2: the chunks the engine takes at once, cut at the quietest window.
    public func chunkPlan(_ kind: EngineKind) -> ChunkPlan {
        ChunkPlan(
            maxSamples: samples(engine(kind).maxChunkSeconds),
            quietWindow: samples(cut.quietWindowSeconds),
            search: samples(cut.searchSeconds))
    }

    /// R4: the shortest chunk the engine is given; a shorter one is padded with silence.
    public func minDecodeSamples(_ kind: EngineKind) -> Int {
        samples(engine(kind).minDecodeSeconds ?? minDecodeSeconds)
    }
}

/// One row of `shared/config/models-mac.json`: the path under the set, and the size and SHA-256 the file must have.
public struct ModelFile: Equatable, Sendable {
    public let path: String
    public let size: Int
    public let sha256: String
}

/// The model manifest, `shared/config/models-mac.json`, as far as the engines need it (models R6).
public struct ModelManifest: Sendable {
    private struct Row: Decodable {
        let name: String
        let size: Int
        let sha256: String
    }

    private let rows: [Row]

    public init(json: Data) throws {
        rows = try JSONDecoder().decode([Row].self, from: json)
    }

    /// The files of `set`, each as its path under `models/<set>/` and its manifest size, in manifest order.
    public func files(of set: String) -> [ModelFile] {
        rows.compactMap { row in
            let parts = row.name.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == set else { return nil }
            return ModelFile(path: String(parts[1]), size: row.size, sha256: row.sha256)
        }
    }
}

/// R1: the configured thread count, but never more than the `available` logical processors, and at least one.
public func threads(configured: Int, available: Int) -> Int {
    max(min(configured, available), 1)
}
