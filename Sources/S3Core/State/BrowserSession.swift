import Foundation
import Combine

public enum ObjectSortField: String, CaseIterable, Sendable {
    case name = "名称"
    case size = "大小"
    case lastModified = "修改时间"
}

public struct DirectoryListingState: Sendable {
    public let prefix: String
    public var folders: [S3ObjectItem]
    public var files: [S3ObjectItem]
    public var isTruncated: Bool
    public var nextContinuationToken: String?

    public init(
        prefix: String,
        folders: [S3ObjectItem],
        files: [S3ObjectItem],
        isTruncated: Bool,
        nextContinuationToken: String?
    ) {
        self.prefix = prefix
        self.folders = folders
        self.files = files
        self.isTruncated = isTruncated
        self.nextContinuationToken = nextContinuationToken
    }
}

public struct FlattenedTreeRow: Identifiable, Sendable {
    public var id: String { item.key }
    public let item: S3ObjectItem
    public let depth: Int
    public let isExpanded: Bool
    public let isLoadingChildren: Bool

    public init(item: S3ObjectItem, depth: Int, isExpanded: Bool, isLoadingChildren: Bool) {
        self.item = item
        self.depth = depth
        self.isExpanded = isExpanded
        self.isLoadingChildren = isLoadingChildren
    }
}

public struct BrowserColumnData: Identifiable, Sendable {
    public var id: String { prefix.isEmpty ? "__root__" : prefix }
    public let columnIndex: Int
    public let prefix: String
    public let title: String
    public let items: [S3ObjectItem]
    public let activeChildFolderKey: String?
    public let isLoading: Bool
    public let isTruncated: Bool

    public init(
        columnIndex: Int,
        prefix: String,
        title: String,
        items: [S3ObjectItem],
        activeChildFolderKey: String?,
        isLoading: Bool,
        isTruncated: Bool
    ) {
        self.columnIndex = columnIndex
        self.prefix = prefix
        self.title = title
        self.items = items
        self.activeChildFolderKey = activeChildFolderKey
        self.isLoading = isLoading
        self.isTruncated = isTruncated
    }
}

/// Independent browser session representing one tab connected to a specific S3 profile.
@MainActor
public final class BrowserSession: ObservableObject, Identifiable {
    public let id: UUID
    public var connection: ConnectionProfile
    private var secretKey: String
    private var sessionToken: String?
    private let configurationOverride: URLSessionConfiguration?

    @Published public var buckets: [S3Bucket] = []
    @Published public var currentBucket: String = ""
    @Published public var currentPrefix: String = ""

    @Published public var viewMode: BrowserViewMode = .treeList {
        didSet {
            if viewMode != oldValue {
                if viewMode == .columns && columnDrillPrefixes.isEmpty {
                    syncColumnDrillFromSelection()
                }
                onNavigationChanged?()
            }
        }
    }

    @Published public private(set) var folders: [S3ObjectItem] = []
    @Published public private(set) var files: [S3ObjectItem] = []
    @Published public var searchQuery: String = ""
    @Published public var sortField: ObjectSortField = .name
    @Published public var sortAscending: Bool = true

    @Published public private(set) var isTruncated: Bool = false
    @Published public private(set) var nextContinuationToken: String? = nil
    @Published public private(set) var isLoading: Bool = false
    @Published public var errorMessage: String? = nil

    // Multi-level tree & Miller column caches
    @Published public private(set) var subdirectoryCache: [String: DirectoryListingState] = [:]
    @Published public private(set) var loadingPrefixes: Set<String> = []
    @Published public private(set) var subdirectoryErrors: [String: String] = [:]
    @Published public private(set) var expandedFolderKeys: Set<String> = []
    @Published public private(set) var columnDrillPrefixes: [String] = []

    @Published public var selectedKeys: Set<String> = []
    @Published public private(set) var inspectedItem: S3ObjectItem? = nil
    @Published public private(set) var inspectedMetadata: S3ObjectMetadata? = nil
    @Published public private(set) var inspectedPreview: S3PreviewContent? = nil
    @Published public private(set) var isLoadingInspector: Bool = false
    @Published public private(set) var inspectorDownloadProgress: Double? = nil
    @Published public var inspectorError: String? = nil

    @Published public private(set) var folderStatsByKey: [String: FolderStats] = [:]
    @Published public private(set) var calculatingFolderKeys: Set<String> = []

    public var onNavigationChanged: (@MainActor () -> Void)?
    public var onManualBucketEntered: (@MainActor (String) -> Void)?
    public var onManualBucketRemoved: (@MainActor (String) -> Void)?

    private var serverListedBuckets: [S3Bucket] = []
    private var backStack: [(bucket: String, prefix: String)] = []
    private var forwardStack: [(bucket: String, prefix: String)] = []
    private var inspectTask: Task<Void, Never>?
    private var listRequestGeneration: UInt64 = 0
    private var sessionEpoch: UInt64 = 0

    public init(
        id: UUID = UUID(),
        connection: ConnectionProfile,
        secretKey: String,
        sessionToken: String? = nil,
        configurationOverride: URLSessionConfiguration? = nil
    ) {
        self.id = id
        self.connection = connection
        self.secretKey = secretKey
        let trimmed = sessionToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sessionToken = (trimmed?.isEmpty == false) ? trimmed : nil
        self.configurationOverride = configurationOverride
    }

    public func updateCredentials(connection: ConnectionProfile, secretKey: String, sessionToken: String? = nil) {
        let trimmed = sessionToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedToken = (trimmed?.isEmpty == false) ? trimmed : nil
        let endpointOrIdentityChanged =
            connection.endpoint != self.connection.endpoint ||
            connection.accessKey != self.connection.accessKey ||
            connection.region != self.connection.region ||
            connection.forcePathStyle != self.connection.forcePathStyle ||
            secretKey != self.secretKey ||
            normalizedToken != self.sessionToken

        self.connection = connection
        self.secretKey = secretKey
        self.sessionToken = normalizedToken

        if endpointOrIdentityChanged {
            sessionEpoch &+= 1
            resetCurrentListingForNavigation()
            serverListedBuckets = []
            buckets = []
            backStack.removeAll()
            forwardStack.removeAll()
            folderStatsByKey.removeAll()
            calculatingFolderKeys.removeAll()
            clearHierarchyState()
            clearInspector()
            errorMessage = nil
            Task { [weak self] in
                await self?.connectInitial()
            }
        } else {
            buckets = mergedBuckets(serverBuckets: serverListedBuckets)
        }
    }

    public func syncCustomBuckets(_ customBuckets: [String]) {
        connection.customBuckets = ConnectionProfile.normalizedCustomBuckets(customBuckets)
        buckets = mergedBuckets(serverBuckets: serverListedBuckets)
    }

    public func removeCustomBucket(_ bucketName: String) {
        let trimmed = bucketName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        connection.customBuckets.removeAll { $0 == trimmed }
        buckets = mergedBuckets(serverBuckets: serverListedBuckets)
        onManualBucketRemoved?(trimmed)
    }

    private func mergedBuckets(serverBuckets: [S3Bucket]) -> [S3Bucket] {
        var result: [S3Bucket] = []
        var seen: Set<String> = []

        func appendIfNew(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            result.append(S3Bucket(name: trimmed))
        }

        for bucket in serverBuckets {
            appendIfNew(bucket.name)
        }
        if !connection.defaultBucket.isEmpty {
            appendIfNew(connection.defaultBucket)
        }
        for custom in connection.customBuckets {
            appendIfNew(custom)
        }
        if !currentBucket.isEmpty {
            appendIfNew(currentBucket)
        }
        return result
    }

    private func resetCurrentListingForNavigation() {
        listRequestGeneration &+= 1
        folders = []
        files = []
        isTruncated = false
        nextContinuationToken = nil
        selectedKeys.removeAll()
    }

    public var tabTitle: String {
        if currentBucket.isEmpty {
            return connection.name
        }
        let cleanedPrefix = currentPrefix.hasSuffix("/") ? String(currentPrefix.dropLast()) : currentPrefix
        if cleanedPrefix.isEmpty {
            return "\(connection.name): \(currentBucket)"
        }
        let lastComponent = (cleanedPrefix as NSString).lastPathComponent
        return "\(connection.name): \(currentBucket)/\(lastComponent)"
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }
    public var canGoUp: Bool { !currentPrefix.isEmpty }

    public var activeTargetPrefix: String {
        if viewMode == .columns, let deepest = columnDrillPrefixes.last {
            return deepest
        }
        return currentPrefix
    }

    public var breadcrumbSegments: [(title: String, prefix: String)] {
        Self.buildBreadcrumbSegments(for: currentPrefix)
    }

    public var effectiveBreadcrumbSegments: [(title: String, prefix: String)] {
        Self.buildBreadcrumbSegments(for: activeTargetPrefix)
    }

    private static func buildBreadcrumbSegments(for prefix: String) -> [(title: String, prefix: String)] {
        let parts = prefix.split(separator: "/").map(String.init)
        var result: [(String, String)] = []
        var acc = ""
        for part in parts {
            acc += "\(part)/"
            result.append((part, acc))
        }
        return result
    }

    public func sortedAndFiltered(folders: [S3ObjectItem], files: [S3ObjectItem], applySearch: Bool = true) -> [S3ObjectItem] {
        let query = applySearch ? searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : ""
        let filteredFolders = query.isEmpty ? folders : folders.filter { $0.name.lowercased().contains(query) }
        let filteredFiles = query.isEmpty ? files : files.filter { $0.name.lowercased().contains(query) }

        let sortedFolders = filteredFolders.sorted { lhs, rhs in
            let cmp = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            return sortAscending ? cmp : !cmp
        }

        let sortedFiles = filteredFiles.sorted { lhs, rhs in
            let asc: Bool
            switch sortField {
            case .name:
                asc = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .size:
                if lhs.size == rhs.size {
                    asc = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                } else {
                    asc = lhs.size < rhs.size
                }
            case .lastModified:
                let lDate = lhs.lastModified ?? .distantPast
                let rDate = rhs.lastModified ?? .distantPast
                if lDate == rDate {
                    asc = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                } else {
                    asc = lDate < rDate
                }
            }
            return sortAscending ? asc : !asc
        }

        return sortedFolders + sortedFiles
    }

    public var displayedItems: [S3ObjectItem] {
        sortedAndFiltered(folders: folders, files: files, applySearch: true)
    }

    /// Normalizes a subdirectory prefix key for cache and hierarchy lookups while preserving any leading slash or spaces.
    public static func canonicalSubdirectoryPrefix(_ raw: String) -> String {
        var cleaned = raw
        if cleaned.contains("\n") || cleaned.contains("\r") {
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return "" }
        if !cleaned.hasSuffix("/") {
            cleaned.append("/")
        }
        return cleaned
    }

    private func shouldApplySearchToSubdirectory(prefix: String) -> Bool {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return false }
        return !prefix.lowercased().contains(query)
    }

    public func subdirectoryState(for rawPrefix: String) -> DirectoryListingState? {
        let prefixKey = Self.canonicalSubdirectoryPrefix(rawPrefix)
        if prefixKey == currentPrefix {
            return DirectoryListingState(
                prefix: currentPrefix,
                folders: folders,
                files: files,
                isTruncated: isTruncated,
                nextContinuationToken: nextContinuationToken
            )
        }
        return subdirectoryCache[prefixKey]
    }

    public func subdirectoryItems(for rawPrefix: String, applySearch: Bool = false) -> [S3ObjectItem] {
        guard let state = subdirectoryState(for: rawPrefix) else { return [] }
        return sortedAndFiltered(folders: state.folders, files: state.files, applySearch: applySearch)
    }

    public func isSubdirectoryLoading(_ rawPrefix: String) -> Bool {
        let prefixKey = Self.canonicalSubdirectoryPrefix(rawPrefix)
        if prefixKey == currentPrefix {
            return isLoading
        }
        return loadingPrefixes.contains(prefixKey)
    }

    public func isSubdirectoryTruncated(_ rawPrefix: String) -> Bool {
        let prefixKey = Self.canonicalSubdirectoryPrefix(rawPrefix)
        if prefixKey == currentPrefix {
            return isTruncated
        }
        return subdirectoryCache[prefixKey]?.isTruncated ?? false
    }

    public func subdirectoryError(for rawPrefix: String) -> String? {
        subdirectoryErrors[Self.canonicalSubdirectoryPrefix(rawPrefix)]
    }

    /// Flattened hierarchy rows for inline Tree List View (`▶ / ▼` nested folders).
    public var flattenedTreeRows: [FlattenedTreeRow] {
        var rows: [FlattenedTreeRow] = []
        var visitedPrefixes: Set<String> = []

        func appendItems(_ items: [S3ObjectItem], depth: Int) {
            for item in items {
                if item.isFolder {
                    let prefixKey = Self.canonicalSubdirectoryPrefix(item.key)
                    let isExpanded = expandedFolderKeys.contains(prefixKey)
                    let isLoadingKids = loadingPrefixes.contains(prefixKey)
                    rows.append(FlattenedTreeRow(
                        item: item,
                        depth: depth,
                        isExpanded: isExpanded,
                        isLoadingChildren: isLoadingKids
                    ))
                    if isExpanded, !visitedPrefixes.contains(prefixKey), let childState = subdirectoryCache[prefixKey] {
                        visitedPrefixes.insert(prefixKey)
                        let children = sortedAndFiltered(
                            folders: childState.folders,
                            files: childState.files,
                            applySearch: shouldApplySearchToSubdirectory(prefix: prefixKey)
                        )
                        appendItems(children, depth: depth + 1)
                    }
                } else {
                    rows.append(FlattenedTreeRow(
                        item: item,
                        depth: depth,
                        isExpanded: false,
                        isLoadingChildren: false
                    ))
                }
            }
        }

        appendItems(displayedItems, depth: 0)
        return rows
    }

    /// Columns array for Finder-style Miller Columns View (Column 0 = currentPrefix, Column 1..N = drilled subfolders).
    public var activeColumns: [BrowserColumnData] {
        var cols: [BrowserColumnData] = []
        let rootTitle: String
        if currentPrefix.isEmpty {
            rootTitle = currentBucket.isEmpty ? "/" : currentBucket
        } else {
            let trimmed = currentPrefix.hasSuffix("/") ? String(currentPrefix.dropLast()) : currentPrefix
            rootTitle = (trimmed as NSString).lastPathComponent
        }

        cols.append(BrowserColumnData(
            columnIndex: 0,
            prefix: currentPrefix,
            title: rootTitle,
            items: displayedItems,
            activeChildFolderKey: columnDrillPrefixes.first,
            isLoading: isLoading,
            isTruncated: isTruncated
        ))

        for idx in 0..<columnDrillPrefixes.count {
            let prefix = Self.canonicalSubdirectoryPrefix(columnDrillPrefixes[idx])
            let trimmed = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
            let title = (trimmed as NSString).lastPathComponent
            let cached = subdirectoryCache[prefix]
            let items = cached.map {
                sortedAndFiltered(
                    folders: $0.folders,
                    files: $0.files,
                    applySearch: shouldApplySearchToSubdirectory(prefix: prefix)
                )
            } ?? []
            let nextActive = (idx + 1 < columnDrillPrefixes.count) ? columnDrillPrefixes[idx + 1] : nil

            cols.append(BrowserColumnData(
                columnIndex: idx + 1,
                prefix: prefix,
                title: title.isEmpty ? prefix : title,
                items: items,
                activeChildFolderKey: nextActive,
                isLoading: loadingPrefixes.contains(prefix),
                isTruncated: cached?.isTruncated ?? false
            ))
        }

        return cols
    }

    public var allKnownItemsByKey: [String: S3ObjectItem] {
        var dict: [String: S3ObjectItem] = [:]
        for item in folders + files {
            dict[item.key] = item
        }
        for state in subdirectoryCache.values {
            for item in state.folders + state.files {
                dict[item.key] = item
            }
        }
        return dict
    }

    public func item(forKey key: String) -> S3ObjectItem? {
        allKnownItemsByKey[key]
    }

    public var selectedObjects: [S3ObjectItem] {
        let lookup = allKnownItemsByKey
        return selectedKeys.compactMap { lookup[$0] }
    }

    public func makeService() -> S3Service {
        S3Service(
            connection: connection,
            secretKey: secretKey,
            sessionToken: sessionToken,
            configurationOverride: configurationOverride
        )
    }

    // MARK: - Navigation & Loading

    public func connectInitial(overrideBucket: String? = nil, overridePrefix: String? = nil) async {
        let epoch = sessionEpoch
        isLoading = true
        errorMessage = nil
        resetCurrentListingForNavigation()
        clearHierarchyState()
        let service = makeService()

        let targetBucket: String
        if let overrideBucket, !overrideBucket.isEmpty {
            targetBucket = overrideBucket
        } else if !connection.defaultBucket.isEmpty {
            targetBucket = connection.defaultBucket
        } else if let lastCustomBucket = connection.customBuckets.last, !lastCustomBucket.isEmpty {
            targetBucket = lastCustomBucket
        } else {
            targetBucket = ""
        }

        if !targetBucket.isEmpty {
            currentBucket = targetBucket
            if let overridePrefix {
                currentPrefix = ConnectionProfile.normalizedPrefix(overridePrefix)
            } else {
                currentPrefix = ConnectionProfile.normalizedPrefix(connection.defaultPrefix)
            }
            buckets = mergedBuckets(serverBuckets: serverListedBuckets)
            onNavigationChanged?()

            await loadCurrentDirectory(reset: true)

            Task { [weak self] in
                guard let self else { return }
                if let list = try? await service.listBuckets(), !list.isEmpty, self.sessionEpoch == epoch {
                    self.serverListedBuckets = list
                    self.buckets = self.mergedBuckets(serverBuckets: list)
                }
            }
            return
        }

        do {
            let list = try await service.listBuckets()
            guard self.sessionEpoch == epoch else { return }
            self.serverListedBuckets = list
            self.buckets = self.mergedBuckets(serverBuckets: list)
            if let first = list.first {
                self.currentBucket = first.name
                self.currentPrefix = ConnectionProfile.normalizedPrefix(overridePrefix ?? connection.defaultPrefix)
                onNavigationChanged?()
                await loadCurrentDirectory(reset: true)
            } else {
                self.folders = []
                self.files = []
                self.isLoading = false
            }
        } catch {
            guard self.sessionEpoch == epoch else { return }
            self.errorMessage = error.localizedDescription
            self.isLoading = false
        }
    }

    public func selectBucket(_ bucketName: String, initialPrefix: String = "", rememberAsCustom: Bool = false) async {
        let trimmed = bucketName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normPrefix = ConnectionProfile.normalizedPrefix(initialPrefix)
        if !currentBucket.isEmpty && (trimmed != currentBucket || normPrefix != currentPrefix) {
            backStack.append((currentBucket, currentPrefix))
            forwardStack.removeAll()
        }
        if rememberAsCustom {
            var updated = connection.customBuckets.filter { $0 != trimmed }
            updated.append(trimmed)
            connection.customBuckets = updated
            onManualBucketEntered?(trimmed)
        }
        currentBucket = trimmed
        currentPrefix = normPrefix
        buckets = mergedBuckets(serverBuckets: serverListedBuckets)
        onNavigationChanged?()
        resetCurrentListingForNavigation()
        clearHierarchyState()
        clearInspector()
        await loadCurrentDirectory(reset: true)
    }

    public func enterFolder(_ folder: S3ObjectItem) async {
        guard folder.isFolder else { return }
        await navigateToPrefix(folder.key)
    }

    public func navigateToPrefix(_ rawPrefix: String, pushHistory: Bool = true) async {
        guard !currentBucket.isEmpty else { return }
        let target = ConnectionProfile.normalizedPrefix(rawPrefix)
        if pushHistory && target != currentPrefix {
            backStack.append((currentBucket, currentPrefix))
            forwardStack.removeAll()
        }
        currentPrefix = target
        onNavigationChanged?()
        resetCurrentListingForNavigation()
        clearHierarchyState()
        clearInspector()
        await loadCurrentDirectory(reset: true)
    }

    public func navigateBreadcrumbInCurrentMode(prefix rawPrefix: String) async {
        let norm = ConnectionProfile.normalizedPrefix(rawPrefix)
        if viewMode == .columns, norm.hasPrefix(currentPrefix) {
            if norm == currentPrefix {
                columnDrillPrefixes.removeAll()
                selectedKeys.removeAll()
                clearInspector()
                return
            }
            if let idx = columnDrillPrefixes.firstIndex(of: norm) {
                columnDrillPrefixes = Array(columnDrillPrefixes.prefix(idx + 1))
                selectedKeys = [norm]
                if let folderItem = item(forKey: norm) {
                    inspect(folderItem)
                }
                return
            }
        }
        await navigateToPrefix(norm)
    }

    public func goBack() async {
        guard let prev = backStack.popLast() else { return }
        forwardStack.append((currentBucket, currentPrefix))
        currentBucket = prev.bucket
        currentPrefix = prev.prefix
        onNavigationChanged?()
        resetCurrentListingForNavigation()
        clearHierarchyState()
        clearInspector()
        await loadCurrentDirectory(reset: true)
    }

    public func goForward() async {
        guard let next = forwardStack.popLast() else { return }
        backStack.append((currentBucket, currentPrefix))
        currentBucket = next.bucket
        currentPrefix = next.prefix
        onNavigationChanged?()
        resetCurrentListingForNavigation()
        clearHierarchyState()
        clearInspector()
        await loadCurrentDirectory(reset: true)
    }

    public func goUp() async {
        guard !currentPrefix.isEmpty else { return }
        var parts = currentPrefix.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return }
        parts.removeLast()
        let parent = parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
        await navigateToPrefix(parent)
    }

    public func refresh() async {
        if currentBucket.isEmpty {
            await connectInitial()
        } else {
            await loadCurrentDirectory(reset: true)
            await refreshOpenSubdirectories()
        }
    }

    public func loadMore() async {
        guard isTruncated, let token = nextContinuationToken, !isLoading else { return }
        await loadCurrentDirectory(reset: false, continuationToken: token)
    }

    private func loadCurrentDirectory(reset: Bool, continuationToken: String? = nil) async {
        guard !currentBucket.isEmpty else {
            isLoading = false
            return
        }
        listRequestGeneration &+= 1
        let reqGen = listRequestGeneration
        let epoch = sessionEpoch
        let targetBucket = currentBucket
        let targetPrefix = currentPrefix

        isLoading = true
        errorMessage = nil
        if reset {
            selectedKeys.removeAll()
        }

        do {
            let service = makeService()
            let page = try await service.listObjectsV2(
                bucket: targetBucket,
                prefix: targetPrefix,
                delimiter: "/",
                maxKeys: 500,
                continuationToken: continuationToken
            )
            guard reqGen == listRequestGeneration,
                  epoch == sessionEpoch,
                  currentBucket == targetBucket,
                  currentPrefix == targetPrefix
            else { return }

            if reset {
                folders = page.folders
                files = page.files
            } else {
                let existingFolderKeys = Set(folders.map(\.key))
                folders.append(contentsOf: page.folders.filter { !existingFolderKeys.contains($0.key) })
                let existingFileKeys = Set(files.map(\.key))
                files.append(contentsOf: page.files.filter { !existingFileKeys.contains($0.key) })
            }
            isTruncated = page.isTruncated
            nextContinuationToken = page.nextContinuationToken
        } catch {
            guard reqGen == listRequestGeneration,
                  epoch == sessionEpoch,
                  currentBucket == targetBucket,
                  currentPrefix == targetPrefix
            else { return }
            errorMessage = error.localizedDescription
        }
        if reqGen == listRequestGeneration && epoch == sessionEpoch && currentBucket == targetBucket && currentPrefix == targetPrefix {
            isLoading = false
        }
    }

    // MARK: - Subdirectory Lazy Loading, Inline Tree & Miller Columns

    public func loadSubdirectory(prefix rawPrefix: String, reset: Bool = true) async {
        guard !currentBucket.isEmpty else { return }
        let normPrefix = Self.canonicalSubdirectoryPrefix(rawPrefix)
        if normPrefix == currentPrefix {
            await loadCurrentDirectory(reset: reset, continuationToken: reset ? nil : nextContinuationToken)
            return
        }

        let existing = subdirectoryCache[normPrefix]
        if !reset && (existing?.isTruncated != true || existing?.nextContinuationToken == nil) {
            return
        }

        let targetBucket = currentBucket
        let epoch = sessionEpoch

        subdirectoryErrors.removeValue(forKey: normPrefix)
        loadingPrefixes.insert(normPrefix)
        defer {
            if epoch == sessionEpoch && currentBucket == targetBucket {
                loadingPrefixes.remove(normPrefix)
            }
        }

        do {
            let page = try await makeService().listObjectsV2(
                bucket: targetBucket,
                prefix: normPrefix,
                delimiter: "/",
                maxKeys: 500,
                continuationToken: reset ? nil : existing?.nextContinuationToken
            )
            guard epoch == sessionEpoch && currentBucket == targetBucket else { return }
            if reset || existing == nil {
                subdirectoryCache[normPrefix] = DirectoryListingState(
                    prefix: normPrefix,
                    folders: page.folders,
                    files: page.files,
                    isTruncated: page.isTruncated,
                    nextContinuationToken: page.nextContinuationToken
                )
            } else if var updated = existing {
                let existingFolders = Set(updated.folders.map(\.key))
                updated.folders.append(contentsOf: page.folders.filter { !existingFolders.contains($0.key) })
                let existingFiles = Set(updated.files.map(\.key))
                updated.files.append(contentsOf: page.files.filter { !existingFiles.contains($0.key) })
                updated.isTruncated = page.isTruncated
                updated.nextContinuationToken = page.nextContinuationToken
                subdirectoryCache[normPrefix] = updated
            }
        } catch {
            guard epoch == sessionEpoch && currentBucket == targetBucket else { return }
            subdirectoryErrors[normPrefix] = error.localizedDescription
            errorMessage = "加载子目录失败: \(error.localizedDescription)"
        }
    }

    public func loadMoreInColumn(prefix: String) async {
        await loadSubdirectory(prefix: prefix, reset: false)
    }

    public func toggleFolderExpansion(_ folder: S3ObjectItem) async {
        guard folder.isFolder else { return }
        let prefixKey = Self.canonicalSubdirectoryPrefix(folder.key)
        if expandedFolderKeys.contains(prefixKey) {
            expandedFolderKeys.remove(prefixKey)
        } else {
            expandedFolderKeys.insert(prefixKey)
            if subdirectoryCache[prefixKey] == nil {
                loadingPrefixes.insert(prefixKey)
                await loadSubdirectory(prefix: prefixKey, reset: true)
            }
        }
    }

    public func expandFolder(_ folder: S3ObjectItem) async {
        guard folder.isFolder else { return }
        let prefixKey = Self.canonicalSubdirectoryPrefix(folder.key)
        expandedFolderKeys.insert(prefixKey)
        if subdirectoryCache[prefixKey] == nil {
            loadingPrefixes.insert(prefixKey)
            await loadSubdirectory(prefix: prefixKey, reset: true)
        }
    }

    public func collapseFolder(_ folder: S3ObjectItem) {
        expandedFolderKeys.remove(Self.canonicalSubdirectoryPrefix(folder.key))
    }

    public func selectColumnFolder(_ folder: S3ObjectItem, atColumnIndex colIndex: Int) async {
        guard folder.isFolder else { return }
        let prefixKey = Self.canonicalSubdirectoryPrefix(folder.key)
        let safePrefixCount = min(max(0, colIndex), columnDrillPrefixes.count)
        columnDrillPrefixes = Array(columnDrillPrefixes.prefix(safePrefixCount))
        columnDrillPrefixes.append(prefixKey)
        selectedKeys = [folder.key]

        let needsFetch = (subdirectoryCache[prefixKey] == nil)
        if needsFetch {
            loadingPrefixes.insert(prefixKey)
        }
        inspect(folder)

        if needsFetch {
            await loadSubdirectory(prefix: prefixKey, reset: true)
        }
    }

    public func selectColumnFile(_ file: S3ObjectItem, atColumnIndex colIndex: Int) {
        let safePrefixCount = min(max(0, colIndex), columnDrillPrefixes.count)
        columnDrillPrefixes = Array(columnDrillPrefixes.prefix(safePrefixCount))
        selectedKeys = [file.key]
        inspect(file)
    }

    public func selectChildFromInspector(_ child: S3ObjectItem, parentFolder: S3ObjectItem) {
        let parentKey = Self.canonicalSubdirectoryPrefix(parentFolder.key)
        if viewMode == .columns {
            if !columnDrillPrefixes.contains(parentKey) {
                if let chain = relativeDrillChain(toPrefix: parentKey), !chain.isEmpty {
                    columnDrillPrefixes = chain
                }
            }
            if child.isFolder {
                let childKey = Self.canonicalSubdirectoryPrefix(child.key)
                if let parentIdx = columnDrillPrefixes.firstIndex(of: parentKey) {
                    columnDrillPrefixes = Array(columnDrillPrefixes.prefix(parentIdx + 1))
                }
                if !columnDrillPrefixes.contains(childKey) {
                    columnDrillPrefixes.append(childKey)
                }
            } else if let parentIdx = columnDrillPrefixes.firstIndex(of: parentKey) {
                columnDrillPrefixes = Array(columnDrillPrefixes.prefix(parentIdx + 1))
            }
        } else {
            expandedFolderKeys.insert(parentKey)
            if child.isFolder {
                expandedFolderKeys.insert(Self.canonicalSubdirectoryPrefix(child.key))
            }
        }
        selectedKeys = [child.key]
        inspect(child)
    }

    public func parentFolderItem(for item: S3ObjectItem) -> S3ObjectItem? {
        let parentPref = Self.parentPrefix(of: item.key)
        guard !parentPref.isEmpty, parentPref != currentPrefix else { return nil }
        if let known = self.item(forKey: parentPref), known.isFolder {
            return known
        }
        let trimmed = parentPref.hasSuffix("/") ? String(parentPref.dropLast()) : parentPref
        let name = (trimmed as NSString).lastPathComponent
        return S3ObjectItem(key: parentPref, name: name.isEmpty ? parentPref : name, isFolder: true)
    }

    private func relativeDrillChain(toPrefix rawTargetPrefix: String) -> [String]? {
        let targetPrefix = Self.canonicalSubdirectoryPrefix(rawTargetPrefix)
        guard !targetPrefix.isEmpty, targetPrefix != currentPrefix else { return [] }
        let basePrefix = currentPrefix
        guard basePrefix.isEmpty || targetPrefix.hasPrefix(basePrefix) else { return nil }
        let remainder = String(targetPrefix.dropFirst(basePrefix.count))
        let parts = remainder.split(separator: "/").map(String.init)
        var acc = basePrefix
        var chain: [String] = []
        for part in parts {
            acc += "\(part)/"
            chain.append(acc)
        }
        return chain
    }

    private func syncColumnDrillFromSelection() {
        let candidateItem: S3ObjectItem? = inspectedItem ?? selectedKeys.first.flatMap { item(forKey: $0) }
        guard let candidate = candidateItem else { return }
        let targetPrefix = candidate.isFolder
            ? Self.canonicalSubdirectoryPrefix(candidate.key)
            : Self.canonicalSubdirectoryPrefix(Self.parentPrefix(of: candidate.key))
        guard let chain = relativeDrillChain(toPrefix: targetPrefix), !chain.isEmpty else { return }
        columnDrillPrefixes = chain
        for prefixKey in chain where subdirectoryCache[prefixKey] == nil && !loadingPrefixes.contains(prefixKey) {
            loadingPrefixes.insert(prefixKey)
            Task { [weak self] in
                await self?.loadSubdirectory(prefix: prefixKey, reset: true)
            }
        }
    }

    private func clearHierarchyState() {
        subdirectoryCache.removeAll()
        loadingPrefixes.removeAll()
        subdirectoryErrors.removeAll()
        expandedFolderKeys.removeAll()
        columnDrillPrefixes.removeAll()
    }

    private func refreshOpenSubdirectories() async {
        let openPrefixes = Set(expandedFolderKeys).union(columnDrillPrefixes).sorted { $0.count < $1.count }
        for prefix in openPrefixes {
            await loadSubdirectory(prefix: prefix, reset: true)
        }
    }

    // MARK: - Folder Creation & Deletion

    public func createNewFolder(named rawName: String, inPrefix rawPrefix: String? = nil) async throws {
        guard !currentBucket.isEmpty else { return }
        let targetBucket = currentBucket
        let epoch = sessionEpoch
        let cleaned = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleaned.isEmpty, !cleaned.contains("/") else {
            throw S3Error.invalidEndpoint("文件夹名称不能为空且不能包含斜杠 '/'")
        }
        let targetPrefix = ConnectionProfile.normalizedPrefix(rawPrefix ?? activeTargetPrefix)
        let folderKey = "\(targetPrefix)\(cleaned)/"
        let service = makeService()
        try await service.createFolder(bucket: targetBucket, folderKey: folderKey)
        if epoch == sessionEpoch && currentBucket == targetBucket {
            await loadCurrentDirectory(reset: true)
            await refreshOpenSubdirectories()
        }
    }

    public func deleteSelectedItems(_ items: [S3ObjectItem]) async throws {
        guard !currentBucket.isEmpty, !items.isEmpty else { return }
        let targetBucket = currentBucket
        let epoch = sessionEpoch
        isLoading = true
        errorMessage = nil
        defer {
            if epoch == sessionEpoch && currentBucket == targetBucket {
                isLoading = false
            }
        }

        let service = makeService()
        var keysToDelete: Set<String> = []
        var deletedFolderKeys: Set<String> = []
        var candidateParentPrefixes: Set<String> = []

        for item in items {
            candidateParentPrefixes.insert(Self.parentPrefix(of: item.key))
            if item.isFolder {
                deletedFolderKeys.insert(item.key)
                let nested = try await service.listAllObjectKeysRecursively(bucket: targetBucket, prefix: item.key)
                for nestedItem in nested {
                    keysToDelete.insert(nestedItem.key)
                }
                keysToDelete.insert(item.key)
            } else {
                keysToDelete.insert(item.key)
            }
        }

        do {
            try await service.deleteObjects(bucket: targetBucket, keys: Array(keysToDelete))
        } catch {
            if epoch == sessionEpoch && currentBucket == targetBucket {
                await loadCurrentDirectory(reset: true)
                await refreshOpenSubdirectories()
                errorMessage = error.localizedDescription
            }
            throw error
        }

        await preserveParentDirectoriesIfEmpty(
            candidateParentPrefixes,
            excludingDeletedFolders: deletedFolderKeys,
            bucket: targetBucket,
            service: service
        )

        guard epoch == sessionEpoch && currentBucket == targetBucket else { return }
        if let inspected = inspectedItem, keysToDelete.contains(inspected.key) {
            clearInspector()
        }
        selectedKeys.subtract(keysToDelete)

        // Trim any deleted prefixes from expanded tree & Miller columns
        expandedFolderKeys = expandedFolderKeys.filter { expandedKey in
            !keysToDelete.contains(where: { deleted in expandedKey.hasPrefix(deleted) })
        }
        if let firstInvalidIdx = columnDrillPrefixes.firstIndex(where: { drilled in
            keysToDelete.contains(where: { deleted in drilled.hasPrefix(deleted) })
        }) {
            columnDrillPrefixes = Array(columnDrillPrefixes.prefix(firstInvalidIdx))
        }

        await loadCurrentDirectory(reset: true)
        await refreshOpenSubdirectories()
    }

    private func preserveParentDirectoriesIfEmpty(
        _ candidatePrefixes: Set<String>,
        excludingDeletedFolders deletedFolderKeys: Set<String>,
        bucket: String,
        service: S3Service
    ) async {
        let prefixes = candidatePrefixes
            .filter { prefix in
                !prefix.isEmpty &&
                !deletedFolderKeys.contains(where: { prefix.hasPrefix($0) })
            }
            .sorted { $0.count > $1.count }

        for prefix in prefixes {
            do {
                let exists = try await service.hasAnyObject(bucket: bucket, prefix: prefix)
                if !exists {
                    try await service.createFolder(bucket: bucket, folderKey: prefix)
                }
            } catch {
                // Best-effort preservation: do not fail an already completed delete/move if
                // creating a 0-byte folder marker is denied by narrow IAM permissions.
            }
        }
    }

    // MARK: - Conflict Detection, Rename, Move, Same-Connection Paste, Folder Stats & Inline Save

    private func destinationExists(
        service: S3Service,
        bucket: String,
        key: String,
        isFolder: Bool
    ) async throws -> Bool {
        do {
            _ = try await service.headObject(bucket: bucket, key: key)
            return true
        } catch S3Error.httpError(let statusCode, _, _) where statusCode == 404 {
            if !isFolder {
                return false
            }
        }
        let page = try await service.listObjectsV2(
            bucket: bucket,
            prefix: key,
            delimiter: nil,
            maxKeys: 1
        )
        return !page.files.isEmpty || !page.folders.isEmpty
    }

    public static func parentPrefix(of key: String) -> String {
        var trimmed = key
        if trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard let slash = trimmed.lastIndex(of: "/") else {
            return ""
        }
        return String(trimmed[...slash])
    }

    public var existingTopLevelNames: Set<String> {
        Set((folders + files).map(\.name))
    }

    public func existingNames(inPrefix rawPrefix: String) -> Set<String> {
        let normPrefix = ConnectionProfile.normalizedPrefix(rawPrefix)
        if normPrefix == currentPrefix {
            return existingTopLevelNames
        }
        if let cached = subdirectoryCache[normPrefix] {
            return Set((cached.folders + cached.files).map(\.name))
        }
        return []
    }

    public func conflictingNames(forTopLevelNames names: [String], inPrefix rawPrefix: String? = nil) -> [String] {
        let existing = existingNames(inPrefix: rawPrefix ?? activeTargetPrefix)
        return names.filter { existing.contains($0) }
    }

    public func calculateFolderSize(for folder: S3ObjectItem) async {
        guard folder.isFolder, !currentBucket.isEmpty else { return }
        let targetBucket = currentBucket
        let epoch = sessionEpoch
        calculatingFolderKeys.insert(folder.key)
        defer {
            if epoch == sessionEpoch && currentBucket == targetBucket {
                calculatingFolderKeys.remove(folder.key)
            }
        }

        do {
            let nested = try await makeService().listAllObjectKeysRecursively(bucket: targetBucket, prefix: folder.key)
            guard epoch == sessionEpoch && currentBucket == targetBucket else { return }
            var totalBytes: Int64 = 0
            var fileCount = 0
            for obj in nested {
                if obj.key.hasSuffix("/") && obj.size == 0 {
                    continue
                }
                totalBytes += obj.size
                fileCount += 1
            }
            folderStatsByKey[folder.key] = FolderStats(totalBytes: totalBytes, fileCount: fileCount)
        } catch {
            if epoch == sessionEpoch && currentBucket == targetBucket {
                errorMessage = "统计目录大小失败: \(error.localizedDescription)"
            }
        }
    }

    public func renameItem(_ item: S3ObjectItem, to rawNewName: String) async throws {
        guard !currentBucket.isEmpty else { return }
        let targetBucket = currentBucket
        let epoch = sessionEpoch
        let cleaned = rawNewName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleaned.isEmpty, !cleaned.contains("/") else {
            throw S3Error.invalidEndpoint("名称不能为空且不能包含斜杠 '/'")
        }
        guard cleaned != item.name else { return }

        let parentPref = Self.parentPrefix(of: item.key)
        let service = makeService()
        let plannedDestKey = item.isFolder ? "\(parentPref)\(cleaned)/" : "\(parentPref)\(cleaned)"
        if try await destinationExists(service: service, bucket: targetBucket, key: plannedDestKey, isFolder: item.isFolder) {
            throw S3Error.invalidEndpoint("目标名称「\(cleaned)」已存在，已取消重命名以避免覆盖")
        }

        if epoch == sessionEpoch && currentBucket == targetBucket {
            isLoading = true
            errorMessage = nil
        }
        defer {
            if epoch == sessionEpoch && currentBucket == targetBucket {
                isLoading = false
            }
        }

        if !item.isFolder {
            try await service.copyObject(
                sourceBucket: targetBucket,
                sourceKey: item.key,
                destinationBucket: targetBucket,
                destinationKey: plannedDestKey
            )
            try await service.deleteObjects(bucket: targetBucket, keys: [item.key])
        } else {
            let newFolderKey = plannedDestKey
            let nested = try await service.listAllObjectKeysRecursively(bucket: targetBucket, prefix: item.key)
            var oldKeys: Set<String> = []

            for child in nested {
                let rel = child.key.hasPrefix(item.key) ? String(child.key.dropFirst(item.key.count)) : child.key
                let destKey = newFolderKey + rel
                try await service.copyObject(
                    sourceBucket: targetBucket,
                    sourceKey: child.key,
                    destinationBucket: targetBucket,
                    destinationKey: destKey
                )
                oldKeys.insert(child.key)
            }
            if nested.isEmpty {
                try await service.createFolder(bucket: targetBucket, folderKey: newFolderKey)
            }
            oldKeys.insert(item.key)
            try await service.deleteObjects(bucket: targetBucket, keys: Array(oldKeys))

            if epoch == sessionEpoch && currentBucket == targetBucket {
                expandedFolderKeys = Set(expandedFolderKeys.map { k in
                    k.hasPrefix(item.key) ? newFolderKey + String(k.dropFirst(item.key.count)) : k
                })
                columnDrillPrefixes = columnDrillPrefixes.map { k in
                    k.hasPrefix(item.key) ? newFolderKey + String(k.dropFirst(item.key.count)) : k
                }
                subdirectoryCache.removeValue(forKey: item.key)
            }
        }

        guard epoch == sessionEpoch && currentBucket == targetBucket else { return }
        if inspectedItem?.key == item.key {
            clearInspector()
        }
        await loadCurrentDirectory(reset: true)
        await refreshOpenSubdirectories()
    }

    public func moveItems(_ items: [S3ObjectItem], toDestinationPrefix rawDestPrefix: String) async throws {
        guard !currentBucket.isEmpty, !items.isEmpty else { return }
        let targetBucket = currentBucket
        let epoch = sessionEpoch
        let destPrefix = ConnectionProfile.normalizedPrefix(rawDestPrefix)

        for item in items where item.isFolder {
            if destPrefix.hasPrefix(item.key) {
                throw S3Error.invalidEndpoint("不能将文件夹「\(item.name)」移动到其自身或子目录中")
            }
        }

        let service = makeService()
        var plannedTargets: Set<String> = []
        for item in items {
            let itemParent = Self.parentPrefix(of: item.key)
            if itemParent == destPrefix { continue }
            let targetKey = item.isFolder ? "\(destPrefix)\(item.name)/" : "\(destPrefix)\(item.name)"
            if !plannedTargets.insert(targetKey).inserted {
                throw S3Error.invalidEndpoint("待移动项中存在同名对象「\(item.name)」，无法移动到同一目录")
            }
            if try await destinationExists(service: service, bucket: targetBucket, key: targetKey, isFolder: item.isFolder) {
                throw S3Error.invalidEndpoint("目标目录已存在同名对象「\(item.name)」，已取消移动以避免覆盖")
            }
        }

        if epoch == sessionEpoch && currentBucket == targetBucket {
            isLoading = true
            errorMessage = nil
        }
        defer {
            if epoch == sessionEpoch && currentBucket == targetBucket {
                isLoading = false
            }
        }

        var keysToDelete: Set<String> = []
        var movedFolderKeys: Set<String> = []
        var candidateParentPrefixes: Set<String> = []

        for item in items {
            let itemParent = Self.parentPrefix(of: item.key)
            if itemParent == destPrefix { continue }
            candidateParentPrefixes.insert(itemParent)

            if !item.isFolder {
                let destKey = "\(destPrefix)\(item.name)"
                try await service.copyObject(
                    sourceBucket: targetBucket,
                    sourceKey: item.key,
                    destinationBucket: targetBucket,
                    destinationKey: destKey
                )
                keysToDelete.insert(item.key)
            } else {
                movedFolderKeys.insert(item.key)
                let targetFolderRoot = "\(destPrefix)\(item.name)/"
                let nested = try await service.listAllObjectKeysRecursively(bucket: targetBucket, prefix: item.key)
                var copiedChildKeys: [String] = []
                for child in nested {
                    let rel = child.key.hasPrefix(item.key) ? String(child.key.dropFirst(item.key.count)) : child.key
                    let destKey = targetFolderRoot + rel
                    try await service.copyObject(
                        sourceBucket: targetBucket,
                        sourceKey: child.key,
                        destinationBucket: targetBucket,
                        destinationKey: destKey
                    )
                    copiedChildKeys.append(child.key)
                }
                if nested.isEmpty {
                    try await service.createFolder(bucket: targetBucket, folderKey: targetFolderRoot)
                }
                keysToDelete.insert(item.key)
                for k in copiedChildKeys {
                    keysToDelete.insert(k)
                }
            }
        }

        if !keysToDelete.isEmpty {
            try await service.deleteObjects(bucket: targetBucket, keys: Array(keysToDelete))
            await preserveParentDirectoriesIfEmpty(
                candidateParentPrefixes,
                excludingDeletedFolders: movedFolderKeys,
                bucket: targetBucket,
                service: service
            )
        }
        guard epoch == sessionEpoch && currentBucket == targetBucket else { return }
        if let inspected = inspectedItem, keysToDelete.contains(inspected.key) {
            clearInspector()
        }
        expandedFolderKeys = expandedFolderKeys.filter { expandedKey in
            !keysToDelete.contains(where: { deleted in expandedKey.hasPrefix(deleted) })
        }
        if let firstInvalidIdx = columnDrillPrefixes.firstIndex(where: { drilled in
            keysToDelete.contains(where: { deleted in drilled.hasPrefix(deleted) })
        }) {
            columnDrillPrefixes = Array(columnDrillPrefixes.prefix(firstInvalidIdx))
        }

        await loadCurrentDirectory(reset: true)
        await refreshOpenSubdirectories()
    }

    public func pasteSameConnection(
        payload: ObjectClipboard.Payload,
        targetPrefix rawTargetPrefix: String? = nil,
        conflictResolution: UploadConflictResolution = .keepBoth
    ) async throws {
        guard !currentBucket.isEmpty, !payload.items.isEmpty else { return }
        let targetBucket = currentBucket
        let epoch = sessionEpoch
        let destPrefix = ConnectionProfile.normalizedPrefix(rawTargetPrefix ?? activeTargetPrefix)

        if payload.sourceBucket == targetBucket {
            for item in payload.items where item.isFolder {
                if destPrefix.hasPrefix(item.key) {
                    throw S3Error.invalidEndpoint("不能将文件夹「\(item.name)」复制到其自身或子目录中")
                }
            }
        }

        isLoading = true
        errorMessage = nil
        defer {
            if epoch == sessionEpoch && currentBucket == targetBucket {
                isLoading = false
            }
        }

        let service = makeService()
        var existing = existingNames(inPrefix: destPrefix)

        for item in payload.items {
            let resolvedName: String
            if existing.contains(item.name) {
                switch conflictResolution {
                case .skip:
                    continue
                case .overwrite:
                    resolvedName = item.name
                case .keepBoth:
                    resolvedName = Self.uniqueCopyName(for: item.name, isFolder: item.isFolder, existing: &existing)
                }
            } else {
                resolvedName = item.name
                existing.insert(resolvedName)
            }

            if !item.isFolder {
                let destKey = "\(destPrefix)\(resolvedName)"
                try await service.copyObject(
                    sourceBucket: payload.sourceBucket,
                    sourceKey: item.key,
                    destinationBucket: targetBucket,
                    destinationKey: destKey
                )
            } else {
                let targetFolderRoot = "\(destPrefix)\(resolvedName)/"
                let nested = try await service.listAllObjectKeysRecursively(
                    bucket: payload.sourceBucket,
                    prefix: item.key
                )
                for child in nested {
                    let rel = child.key.hasPrefix(item.key) ? String(child.key.dropFirst(item.key.count)) : child.key
                    let destKey = targetFolderRoot + rel
                    try await service.copyObject(
                        sourceBucket: payload.sourceBucket,
                        sourceKey: child.key,
                        destinationBucket: targetBucket,
                        destinationKey: destKey
                    )
                }
                if nested.isEmpty {
                    try await service.createFolder(bucket: targetBucket, folderKey: targetFolderRoot)
                }
            }
        }

        if epoch == sessionEpoch && currentBucket == targetBucket {
            await loadCurrentDirectory(reset: true)
            await refreshOpenSubdirectories()
        }
    }

    public func saveEditedText(_ newContent: String, for item: S3ObjectItem) async throws {
        guard !currentBucket.isEmpty, !item.isFolder else { return }
        let targetBucket = currentBucket
        let epoch = sessionEpoch
        let data = Data(newContent.utf8)
        let matchingMeta = (inspectedItem?.key == item.key) ? inspectedMetadata : nil
        let contentType = matchingMeta?.contentType ?? "text/plain; charset=utf-8"
        let userMeta = matchingMeta?.userMetadata ?? [:]
        let service = makeService()

        try await service.putObjectData(
            data,
            bucket: targetBucket,
            key: item.key,
            contentType: contentType,
            userMetadata: userMeta
        )

        let updatedMeta = try? await service.headObject(bucket: targetBucket, key: item.key)
        guard epoch == sessionEpoch && currentBucket == targetBucket else { return }
        if inspectedItem?.key == item.key {
            if let updatedMeta {
                inspectedMetadata = updatedMeta
            }
            inspectedPreview = .text(content: newContent, isTruncated: false, totalSize: Int64(data.count), isLossyDecoded: false)
        }
        await loadCurrentDirectory(reset: true)
        await refreshOpenSubdirectories()
    }

    public static func uniqueCopyName(for rawName: String, isFolder: Bool, existing: inout Set<String>) -> String {
        if !existing.contains(rawName) {
            existing.insert(rawName)
            return rawName
        }

        let base: String
        let ext: String
        if !isFolder, let dot = rawName.lastIndex(of: "."), dot != rawName.startIndex {
            base = String(rawName[..<dot])
            ext = String(rawName[dot...])
        } else {
            base = rawName
            ext = ""
        }

        var counter = 1
        while true {
            let candidate = "\(base) (\(counter))\(ext)"
            if !existing.contains(candidate) {
                existing.insert(candidate)
                return candidate
            }
            counter += 1
        }
    }

    // MARK: - Inspector & Presigned URL

    public func inspect(_ item: S3ObjectItem, forceDownloadLargeFile: Bool = false) {
        inspectTask?.cancel()
        inspectedItem = item
        inspectedMetadata = nil
        inspectedPreview = nil
        inspectorError = nil
        inspectorDownloadProgress = nil

        guard !item.isFolder else {
            isLoadingInspector = false
            let prefixKey = Self.canonicalSubdirectoryPrefix(item.key)
            if !currentBucket.isEmpty && subdirectoryCache[prefixKey] == nil && !loadingPrefixes.contains(prefixKey) {
                loadingPrefixes.insert(prefixKey)
                Task { [weak self] in
                    await self?.loadSubdirectory(prefix: prefixKey, reset: true)
                }
            }
            return
        }
        guard !currentBucket.isEmpty else {
            isLoadingInspector = false
            return
        }

        isLoadingInspector = true
        let bucket = currentBucket
        let service = makeService()

        inspectTask = Task { [weak self] in
            guard let self else { return }
            do {
                async let metaFuture = service.headObject(bucket: bucket, key: item.key)
                async let previewFuture = service.fetchPreview(
                    item: item,
                    bucket: bucket,
                    forceDownloadLargeFile: forceDownloadLargeFile
                ) { [weak self] written, total in
                    Task { @MainActor [weak self] in
                        if total > 0 {
                            self?.inspectorDownloadProgress = min(1.0, max(0.0, Double(written) / Double(total)))
                        }
                    }
                }
                let (meta, preview) = try await (metaFuture, previewFuture)
                guard !Task.isCancelled else { return }
                self.inspectedMetadata = meta
                self.inspectedPreview = preview
                self.inspectorDownloadProgress = nil
                self.isLoadingInspector = false
            } catch is CancellationError {
                self.inspectorDownloadProgress = nil
                self.isLoadingInspector = false
            } catch {
                guard !Task.isCancelled else { return }
                self.inspectorError = error.localizedDescription
                self.inspectorDownloadProgress = nil
                self.isLoadingInspector = false
            }
        }
    }

    public func prepareQuickLookURL(for item: S3ObjectItem) async throws -> URL {
        guard !item.isFolder, !currentBucket.isEmpty else {
            throw S3Error.invalidEndpoint("无法预览文件夹")
        }
        if inspectedItem?.key == item.key,
           case .quickLookFile(let url) = inspectedPreview,
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return try await makeService().fetchQuickLookFileURL(item: item, bucket: currentBucket)
    }

    public func clearInspector() {
        inspectTask?.cancel()
        inspectedItem = nil
        inspectedMetadata = nil
        inspectedPreview = nil
        inspectorError = nil
        inspectorDownloadProgress = nil
        isLoadingInspector = false
    }

    public func generatePresignedURL(for item: S3ObjectItem, expiresIn: Int) throws -> URL {
        guard !currentBucket.isEmpty else {
            throw S3Error.invalidEndpoint("未选择 Bucket")
        }
        return try makeService().generatePresignedURL(
            bucket: currentBucket,
            key: item.key,
            expiresIn: expiresIn
        )
    }
}
