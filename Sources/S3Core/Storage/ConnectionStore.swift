import Foundation
import Combine

/// Persists saved S3 connections (`connections.json`), favorite bookmarks (`bookmarks.json`),
/// and coordinates encrypted Secret Keys via `CredentialVault`.
@MainActor
public final class ConnectionStore: ObservableObject {
    @Published public private(set) var connections: [ConnectionProfile] = []
    @Published public private(set) var folders: [ConnectionFolder] = []
    @Published public private(set) var bookmarks: [BookmarkItem] = []

    public let storageDirectory: URL
    private let connectionsFileURL: URL
    private let foldersFileURL: URL
    private let bookmarksFileURL: URL
    private let vault: CredentialVault

    public init(storageDirectory: URL? = nil) {
        let dir = storageDirectory ?? Self.defaultStorageDirectory()
        self.storageDirectory = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.connectionsFileURL = dir.appendingPathComponent("connections.json")
        self.foldersFileURL = dir.appendingPathComponent("connection_folders.json")
        self.bookmarksFileURL = dir.appendingPathComponent("bookmarks.json")
        self.vault = CredentialVault(storageDirectory: dir)
        loadConnections()
        loadFolders()
        loadBookmarks()
    }

    public static func defaultStorageDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("S3Client", isDirectory: true)
    }

    public func secretKey(for connectionId: UUID) -> String {
        vault.secretKey(for: connectionId) ?? ""
    }

    public func sessionToken(for connectionId: UUID) -> String {
        vault.sessionToken(for: connectionId) ?? ""
    }

    public func connection(for id: UUID) -> ConnectionProfile? {
        connections.first { $0.id == id }
    }

    public func saveConnection(_ profile: ConnectionProfile, secretKey: String, sessionToken: String = "") throws {
        var normalized = profile
        normalized.defaultPrefix = ConnectionProfile.normalizedPrefix(profile.defaultPrefix)

        if let index = connections.firstIndex(where: { $0.id == normalized.id }) {
            connections[index] = normalized
        } else {
            connections.append(normalized)
        }

        try vault.setSecretKey(secretKey, for: normalized.id)
        try vault.setSessionToken(sessionToken.isEmpty ? nil : sessionToken, for: normalized.id)
        try persistConnections()
    }

    @discardableResult
    public func rememberCustomBucket(_ bucketName: String, for connectionId: UUID) -> ConnectionProfile? {
        let trimmed = bucketName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = connections.firstIndex(where: { $0.id == connectionId }) else {
            return nil
        }
        var updated = connections[idx].customBuckets.filter { $0 != trimmed }
        updated.append(trimmed)
        connections[idx].customBuckets = updated
        try? persistConnections()
        return connections[idx]
    }

    @discardableResult
    public func removeCustomBucket(_ bucketName: String, for connectionId: UUID) -> ConnectionProfile? {
        let trimmed = bucketName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = connections.firstIndex(where: { $0.id == connectionId }) else {
            return nil
        }
        let filtered = connections[idx].customBuckets.filter { $0 != trimmed }
        guard filtered != connections[idx].customBuckets else {
            return connections[idx]
        }
        connections[idx].customBuckets = filtered
        try? persistConnections()
        return connections[idx]
    }

    public func deleteConnection(id: UUID) throws {
        connections.removeAll { $0.id == id }
        bookmarks.removeAll { $0.connectionId == id }
        try vault.removeSecretKey(for: id)
        try? vault.removeSessionToken(for: id)
        try persistConnections()
        try? persistBookmarks()
    }

    // MARK: - Connection Folders

    public func folder(for id: UUID) -> ConnectionFolder? {
        folders.first { $0.id == id }
    }

    public func connections(inFolder folderId: UUID?) -> [ConnectionProfile] {
        if let folderId {
            return connections.filter { $0.folderId == folderId }
        }
        let validFolderIds = Set(folders.map(\.id))
        return connections.filter { profile in
            guard let assigned = profile.folderId else { return true }
            return !validFolderIds.contains(assigned)
        }
    }

    @discardableResult
    public func createFolder(named rawName: String) throws -> ConnectionFolder {
        let cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw S3Error.invalidEndpoint("文件夹名称不能为空")
        }
        guard !folders.contains(where: { $0.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame }) else {
            throw S3Error.invalidEndpoint("已存在同名文件夹「\(cleaned)」")
        }
        let folder = ConnectionFolder(name: cleaned, isExpanded: true)
        folders.append(folder)
        try persistFolders()
        return folder
    }

    public func renameFolder(id: UUID, to rawName: String) throws {
        let cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw S3Error.invalidEndpoint("文件夹名称不能为空")
        }
        guard !folders.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame }) else {
            throw S3Error.invalidEndpoint("已存在同名文件夹「\(cleaned)」")
        }
        guard let idx = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[idx].name = cleaned
        try persistFolders()
    }

    public func toggleFolderExpanded(id: UUID) {
        guard let idx = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[idx].isExpanded.toggle()
        try? persistFolders()
    }

    public func setFolderExpanded(id: UUID, expanded: Bool) {
        guard let idx = folders.firstIndex(where: { $0.id == id }),
              folders[idx].isExpanded != expanded
        else { return }
        folders[idx].isExpanded = expanded
        try? persistFolders()
    }

    public func deleteFolder(id: UUID) throws {
        for idx in connections.indices where connections[idx].folderId == id {
            connections[idx].folderId = nil
        }
        folders.removeAll { $0.id == id }
        try persistConnections()
        try persistFolders()
    }

    public func moveConnection(id: UUID, toFolder folderId: UUID?) throws {
        if let folderId {
            guard folders.contains(where: { $0.id == folderId }) else {
                throw S3Error.invalidEndpoint("目标文件夹不存在")
            }
        }
        guard let idx = connections.firstIndex(where: { $0.id == id }) else { return }
        connections[idx].folderId = folderId
        try persistConnections()
    }

    // MARK: - Bookmarks

    public func isBookmarked(connectionId: UUID, bucket: String, prefix: String) -> Bool {
        let normPrefix = ConnectionProfile.normalizedPrefix(prefix)
        return bookmarks.contains {
            $0.connectionId == connectionId && $0.bucket == bucket && $0.prefix == normPrefix
        }
    }

    public func addBookmark(title: String, connectionId: UUID, bucket: String, prefix: String) throws {
        let normPrefix = ConnectionProfile.normalizedPrefix(prefix)
        guard !bucket.isEmpty else { return }
        if isBookmarked(connectionId: connectionId, bucket: bucket, prefix: normPrefix) { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = normPrefix.isEmpty
            ? bucket
            : (normPrefix.hasSuffix("/") ? String(normPrefix.dropLast()) : normPrefix)
        let item = BookmarkItem(
            title: trimmedTitle.isEmpty ? fallbackTitle : trimmedTitle,
            connectionId: connectionId,
            bucket: bucket,
            prefix: normPrefix
        )
        bookmarks.append(item)
        try persistBookmarks()
    }

    public func deleteBookmark(id: UUID) throws {
        bookmarks.removeAll { $0.id == id }
        try persistBookmarks()
    }

    public func toggleBookmark(connectionId: UUID, bucket: String, prefix: String, title: String) throws {
        let normPrefix = ConnectionProfile.normalizedPrefix(prefix)
        if let existing = bookmarks.first(where: {
            $0.connectionId == connectionId && $0.bucket == bucket && $0.prefix == normPrefix
        }) {
            try deleteBookmark(id: existing.id)
        } else {
            try addBookmark(title: title, connectionId: connectionId, bucket: bucket, prefix: normPrefix)
        }
    }

    // MARK: - Private

    private func loadConnections() {
        guard FileManager.default.fileExists(atPath: connectionsFileURL.path) else {
            connections = []
            return
        }
        do {
            let data = try Data(contentsOf: connectionsFileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            connections = try decoder.decode([ConnectionProfile].self, from: data)
        } catch {
            connections = []
        }
    }

    private func persistConnections() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(connections)
        try data.write(to: connectionsFileURL, options: .atomic)
    }

    private func loadFolders() {
        guard FileManager.default.fileExists(atPath: foldersFileURL.path) else {
            folders = []
            return
        }
        do {
            let data = try Data(contentsOf: foldersFileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            folders = try decoder.decode([ConnectionFolder].self, from: data)
        } catch {
            folders = []
        }
    }

    private func persistFolders() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(folders)
        try data.write(to: foldersFileURL, options: .atomic)
    }

    private func loadBookmarks() {
        guard FileManager.default.fileExists(atPath: bookmarksFileURL.path) else {
            bookmarks = []
            return
        }
        do {
            let data = try Data(contentsOf: bookmarksFileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            bookmarks = try decoder.decode([BookmarkItem].self, from: data)
        } catch {
            bookmarks = []
        }
    }

    private func persistBookmarks() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(bookmarks)
        try data.write(to: bookmarksFileURL, options: .atomic)
    }
}
