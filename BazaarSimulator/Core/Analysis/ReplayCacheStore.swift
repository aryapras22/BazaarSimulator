import CryptoKit
import Foundation
import os

/// Frame-stripped simulation measurements paired with their replay for on-disk caching.
nonisolated struct CachedMeasuredRun: Sendable, Equatable, Codable {
    var blockColumns = 0
    var blockCount = 0
    var blockArea: [Double] = []
    var blockSamples: [Float] = []
    var flowPerMinute: [Double] = []
    var tileColumns = 0
    var tileCount = 0
    var enteredPeople = 0
    var replay: SimulationReplay?
}

nonisolated extension CachedMeasuredRun {
    init(measured: CrowdMeasurements, replay: SimulationReplay?) {
        self.blockColumns = measured.blockColumns
        self.blockCount = measured.blockCount
        self.blockArea = measured.blockArea
        self.blockSamples = measured.blockSamples
        self.flowPerMinute = measured.flowPerMinute
        self.tileColumns = measured.tileColumns
        self.tileCount = measured.tileCount
        self.enteredPeople = measured.enteredPeople
        self.replay = replay
    }

    var measured: CrowdMeasurements {
        CrowdMeasurements(
            blockColumns: blockColumns,
            blockCount: blockCount,
            blockArea: blockArea,
            blockSamples: blockSamples,
            flowPerMinute: flowPerMinute,
            frames: [],
            tileColumns: tileColumns,
            tileCount: tileCount,
            enteredPeople: enteredPeople
        )
    }

    var asMeasuredRun: (measured: CrowdMeasurements, replay: SimulationReplay?) {
        (measured: measured, replay: replay)
    }
}

/// Deterministic cache key builder for focus-free simulation inputs.
enum ReplayCacheKey {
    static let formatVersion = "v1"

    static func key(for input: SimulationInput) -> String? {
        var focusFree = input
        focusFree.focus = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let encoded = try? encoder.encode(focusFree) else { return nil }
        var hasher = SHA256()
        hasher.update(data: Data(formatVersion.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: encoded)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Persists measured simulation runs across launches.
nonisolated protocol ReplayCacheStoring: Sendable {
    func load(forKey key: String) -> CachedMeasuredRun?
    func save(_ run: CachedMeasuredRun, forKey key: String)
}

/// File-backed replay cache store under Application Support.
nonisolated final class FileReplayCacheStore: ReplayCacheStoring, @unchecked Sendable {
    static let defaultMaxBytes = 200 * 1024 * 1024
    private static let fileExtension = "replaycache"

    static var defaultRoot: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BazaarSimulator", isDirectory: true)
            .appendingPathComponent("ReplayCache", isDirectory: true)
    }

    let root: URL
    let maxBytes: Int
    private let queue = DispatchQueue(label: "BazaarSimulator.ReplayCacheStore")
    private let logger = Logger(subsystem: "BazaarSimulator", category: "ReplayCacheStore")

    init(
        root: URL = FileReplayCacheStore.defaultRoot,
        maxBytes: Int = FileReplayCacheStore.defaultMaxBytes
    ) {
        self.root = root
        self.maxBytes = maxBytes
    }

    func fileURL(forKey key: String) -> URL {
        root.appendingPathComponent("\(key).\(Self.fileExtension)")
    }

    func load(forKey key: String) -> CachedMeasuredRun? {
        let url = fileURL(forKey: key)
        return queue.sync {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            do {
                let compressed = try Data(contentsOf: url)
                let run = try Self.decode(compressed)
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                return run
            } catch {
                logger.warning(
                    "Removing corrupt replay cache \(url.lastPathComponent): \(error.localizedDescription)"
                )
                try? FileManager.default.removeItem(at: url)
                return nil
            }
        }
    }

    func save(_ run: CachedMeasuredRun, forKey key: String) {
        let compressed: Data
        do {
            compressed = try Self.encode(run)
        } catch {
            logger.error("Could not encode replay cache \(key): \(error.localizedDescription)")
            return
        }
        let url = fileURL(forKey: key)
        queue.sync {
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try compressed.write(to: url, options: .atomic)
                evictIfNeeded(preserving: url)
            } catch {
                logger.error("Could not write replay cache \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    private static func encode(_ run: CachedMeasuredRun) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(run)
        return try (data as NSData).compressed(using: .lzfse) as Data
    }

    private static func decode(_ data: Data) throws -> CachedMeasuredRun {
        let decompressed = try (data as NSData).decompressed(using: .lzfse) as Data
        return try PropertyListDecoder().decode(CachedMeasuredRun.self, from: decompressed)
    }

    private func evictIfNeeded(preserving protectedURL: URL) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }

        let entries: [(url: URL, size: Int, modifiedAt: Date)] = urls.compactMap { url in
            guard url.pathExtension == Self.fileExtension,
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let size = values.fileSize else { return nil }
            return (url, size, values.contentModificationDate ?? .distantPast)
        }

        var totalBytes = entries.reduce(0) { $0 + $1.size }
        guard totalBytes > maxBytes else { return }

        let protectedName = protectedURL.lastPathComponent
        let evictable = entries
            .filter { $0.url.lastPathComponent != protectedName }
            .sorted { lhs, rhs in
                if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt < rhs.modifiedAt }
                return lhs.url.lastPathComponent < rhs.url.lastPathComponent
            }

        for entry in evictable where totalBytes > maxBytes {
            if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                totalBytes -= entry.size
            }
        }
    }
}
