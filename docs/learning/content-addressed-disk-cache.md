# Content-addressed on-disk replay cache

## What it is

`FileReplayCacheStore` persists measured simulation runs across app launches under Application Support (`BazaarSimulator/ReplayCache`), keyed by a SHA-256 digest of the simulation input. Each `.replaycache` file stores a `CachedMeasuredRun` (frame-stripped `CrowdMeasurements` paired with an optional `SimulationReplay`) encoded as an LZFSE-compressed binary property list, bounded by a 200 MB least-recently-used cap tracked via file modification dates.

## Why this and not SavedAnalysis or memory only

Keeping replays only in memory loses all computed runs when the app quits, forcing every launch to re-simulate from scratch. Saving the replay inside `SavedAnalysis` would change a persisted shape stored through SwiftData and grow every saved run, including runs nobody opens in the simulator again.

A content-addressed cache in Application Support lets identical inputs share one entry across launches and can be deleted at any time without losing anything the user saved: a miss only costs a new simulation. The trade-off is disk space, capped at 200 MB by default. The small test hall's replay shrinks from about 4.3 MB of raw JSON to about 249 KB as an LZFSE-compressed binary property list. Real venues have more visitors and a larger footfall grid, so expect larger entries and fewer of them under the cap.

## How it works

1. Derive the key in `ReplayCacheKey.key(for:)`: copy `SimulationInput`, set `focus` to `nil` so different focus windows reuse the same simulation, and encode it with `JSONEncoder` using `.sortedKeys`. Feed `formatVersion` (`"v1"`), a zero byte separator, and the JSON bytes into CryptoKit `SHA256`, then format the digest as 64 lowercase hex characters.
2. Load on demand: `AnalysisService` checks its in-memory `cache` and `measuredRuns` first, then calls `FileReplayCacheStore.load(forKey:)` on a detached task. Inside the store's serial `DispatchQueue`, `load` checks whether `<key>.replaycache` exists, reads the file, decompresses it with LZFSE, decodes the binary property list into `CachedMeasuredRun`, and updates the file's `.modificationDate` to `Date()` so it counts as recently used.
3. Handle corrupt files: if reading, decompressing, or decoding throws an error, `load` logs a warning, deletes the broken `.replaycache` file via `FileManager`, and returns `nil` so the caller simulates a fresh run.
4. Save after a run: `AnalysisService` strips raw `frames` and calls `FileReplayCacheStore.save(_:forKey:)`. Outside the queue, `encode` serializes `CachedMeasuredRun` with `PropertyListEncoder` (`.binary`) and compresses the data using `(data as NSData).compressed(using: .lzfse)`. Inside `queue.sync`, `save` creates the `ReplayCache` directory if needed, writes the file atomically, and runs eviction.
5. Evict old entries: `evictIfNeeded(preserving:)` lists regular `.replaycache` files with their sizes and `contentModificationDate` values. If total size exceeds `maxBytes` (200 MB), it filters out the newly saved file, sorts the rest oldest modification date first (breaking ties by filename), and removes files until the total fits within the cap.

## Terms

Content-addressed cache: a store whose lookup key is a cryptographic hash of the input rather than a random ID or user-chosen name.

LRU eviction: removing the least recently used entries first when storage exceeds a limit, tracked here by updating `modificationDate` on every cache hit.

LZFSE: Apple's lossless compression algorithm accessed through `NSData.compressed(using:)` and `decompressed(using:)`.

## Pitfalls

Unstable encodings: hashing `JSONEncoder` output without `.sortedKeys`, or encoding collections with non-deterministic order, produces different keys for identical inputs and causes silent cache misses.

Dictionaries and sets in the key: `.sortedKeys` only orders String-keyed containers. A `Set`, or a dictionary keyed by anything else, encodes in hash order, and Swift seeds hashing per launch, so the key would change on every relaunch and the cache would never hit. A test that builds two services in one process cannot catch this. None of the types inside `SimulationInput` hold one today; adding one needs a sorted array in its encoding.

Forgetting a version bump: changing `SimulationInput`, `CachedMeasuredRun`, or the encoding format without bumping `ReplayCacheKey.formatVersion` makes the cache either miss silently or fail to decode old files.

Using Swift `Hasher`: `Hasher` is seeded randomly on every process launch, so `hashValue` cannot identify files across app restarts.

Eviction racing with reads: if eviction ran concurrently with `load`, it could delete a file while it is being read or having its modification date updated. `FileReplayCacheStore` prevents this by serializing `load`, `save`, and `evictIfNeeded` on one `DispatchQueue` and excluding the just-written URL during eviction.

## Further reading

Apple CryptoKit `SHA256`: https://developer.apple.com/documentation/cryptokit/sha256

`JSONEncoder.OutputFormatting.sortedKeys`: https://developer.apple.com/documentation/foundation/jsonencoder/outputformatting/sortedkeys

`NSData.compressed(using:)`: https://developer.apple.com/documentation/foundation/nsdata/compressed(using:)

`FileManager`: https://developer.apple.com/documentation/foundation/filemanager
