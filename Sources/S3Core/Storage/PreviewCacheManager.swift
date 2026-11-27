import Foundation

/// Manages temporary local cached files for macOS Quick Look / PDF previews,
/// preserving exact filenames and extensions so system Quick Look generators match UTIs cleanly.
/// Enforces an LRU disk capacity limit (500 MB by default).
public final class PreviewCacheManager: @unchecked Sendable {
    public static let shared = PreviewCacheManager()
    public static let defaultMaxCacheBytes: Int64 = 500 * 1024 * 1024

    public let rootDirectory: URL
    public let maxCacheBytes: Int64

    public init(rootDirectory: URL? = nil, maxCacheBytes: Int64 = defaultMaxCacheBytes) {
        self.rootDirectory = rootDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("s3client-ql-cache", isDirectory: true)
        self.maxCacheBytes = max(1024, maxCacheBytes)
    }

    public func cachedFileURL(connectionId: UUID, bucket: String, item: S3ObjectItem) -> URL {
        let rawIdentity = "\(connectionId.uuidString)|\(bucket)|\(item.key)|\(item.etag ?? "")|\(item.size)"
        let folderHash = String(AWSV4Signer.sha256Hex(Data(rawIdentity.utf8)).prefix(20))

        var safeName = item.name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if safeName.isEmpty {
            safeName = "preview"
        }

        return rootDirectory
            .appendingPathComponent(folderHash, isDirectory: true)
            .appendingPathComponent(safeName, isDirectory: false)
    }

    public func existingCachedFile(connectionId: UUID, bucket: String, item: S3ObjectItem) -> URL? {
        let url = cachedFileURL(connectionId: connectionId, bucket: bucket, item: item)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        if item.size > 0 {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let diskSize = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
            if diskSize != item.size {
                return nil
            }
        }
        // Touch modification date for LRU access tracking
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    public func currentCacheSizeBytes() -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDirectory.path) else { return 0 }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles],
            errorHandler: nil
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    public func enforceLimitIfNeeded() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDirectory.path) else { return }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles],
            errorHandler: nil
        ) else {
            return
        }

        var entries: [(url: URL, size: Int64, mtime: Date)] = []
        var totalBytes: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            let mtime = values.contentModificationDate ?? .distantPast
            entries.append((fileURL, size, mtime))
            totalBytes += size
        }

        guard totalBytes > maxCacheBytes else { return }
        let targetBytes = Int64(Double(maxCacheBytes) * 0.8)
        let sortedOldestFirst = entries.sorted { $0.mtime < $1.mtime }

        for entry in sortedOldestFirst {
            if totalBytes <= targetBytes { break }
            try? fm.removeItem(at: entry.url)
            let parentDir = entry.url.deletingLastPathComponent()
            if parentDir != rootDirectory,
               let remaining = try? fm.contentsOfDirectory(atPath: parentDir.path),
               remaining.isEmpty {
                try? fm.removeItem(at: parentDir)
            }
            totalBytes -= entry.size
        }
    }

    public func clearAll() {
        try? FileManager.default.removeItem(at: rootDirectory)
    }
}
