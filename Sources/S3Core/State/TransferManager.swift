import Foundation
import Combine
import UniformTypeIdentifiers

/// Global background transfer queue decoupled from browser session tabs.
/// Supports concurrent uploads (single PUT & multipart), downloads, cross-connection streaming copies,
/// conflict resolution, recursive directory traversal, speed tracking, cancellation, and retries.
@MainActor
public final class TransferManager: ObservableObject {
    @Published public private(set) var tasks: [TransferTask] = []
    @Published public private(set) var isPreparingTasks: Bool = false

    public let maxConcurrent: Int
    public var multipartThresholdBytes: Int64
    public var multipartChunkBytes: Int

    private let configurationOverride: URLSessionConfiguration?
    private var runningHandles: [UUID: Task<Void, Never>] = [:]
    private var activeAttemptIds: [UUID: UUID] = [:]
    private var taskContexts: [UUID: TaskExecutionContext] = [:]
    private var lastSpeedSamples: [UUID: (bytes: Int64, timestamp: TimeInterval)] = [:]
    public var onUploadCompleted: (@MainActor (_ connectionId: UUID, _ bucket: String, _ parentPrefix: String) -> Void)?

    private struct TaskExecutionContext: Sendable {
        let destConnection: ConnectionProfile
        let destSecretKey: String
        let destSessionToken: String?
        let sourceConnection: ConnectionProfile?
        let sourceSecretKey: String?
        let sourceSessionToken: String?
        let retryFolderItem: S3ObjectItem?
        let retryConflictResolution: UploadConflictResolution?
        let retryExistingNames: Set<String>?

        init(
            destConnection: ConnectionProfile,
            destSecretKey: String,
            destSessionToken: String? = nil,
            sourceConnection: ConnectionProfile?,
            sourceSecretKey: String?,
            sourceSessionToken: String? = nil,
            retryFolderItem: S3ObjectItem? = nil,
            retryConflictResolution: UploadConflictResolution? = nil,
            retryExistingNames: Set<String>? = nil
        ) {
            self.destConnection = destConnection
            self.destSecretKey = destSecretKey
            self.destSessionToken = destSessionToken
            self.sourceConnection = sourceConnection
            self.sourceSecretKey = sourceSecretKey
            self.sourceSessionToken = sourceSessionToken
            self.retryFolderItem = retryFolderItem
            self.retryConflictResolution = retryConflictResolution
            self.retryExistingNames = retryExistingNames
        }
    }

    public init(
        maxConcurrent: Int = 4,
        multipartThresholdBytes: Int64 = 32 * 1024 * 1024,
        multipartChunkBytes: Int = 8 * 1024 * 1024,
        configurationOverride: URLSessionConfiguration? = nil
    ) {
        self.maxConcurrent = max(1, maxConcurrent)
        self.multipartThresholdBytes = max(1024, multipartThresholdBytes)
        self.multipartChunkBytes = max(1024, multipartChunkBytes)
        self.configurationOverride = configurationOverride
    }

    public var activeCount: Int {
        tasks.filter { $0.status.isActive }.count
    }

    public var completedCount: Int {
        tasks.filter { $0.status == .completed }.count
    }

    public var failedCount: Int {
        tasks.filter {
            if case .failed = $0.status { return true }
            return false
        }.count
    }

    public var totalActiveSpeed: Double {
        tasks
            .filter { $0.status == .inProgress }
            .reduce(0) { $0 + $1.bytesPerSecond }
    }

    // MARK: - Enqueue Uploads (Files & Recursive Folders with Conflict Handling)

    public func enqueueUpload(
        urls: [URL],
        connection: ConnectionProfile,
        secretKey: String,
        sessionToken: String? = nil,
        bucket: String,
        targetPrefix: String,
        conflictResolution: UploadConflictResolution = .overwrite,
        existingItemNames: Set<String> = []
    ) async {
        guard !urls.isEmpty, !bucket.isEmpty else { return }
        isPreparingTasks = true
        defer { isPreparingTasks = false }

        let normalizedPrefix = ConnectionProfile.normalizedPrefix(targetPrefix)
        let threshold = multipartThresholdBytes
        let scannedItems = await Task.detached(priority: .userInitiated) {
            Self.scanLocalURLsForUpload(
                urls: urls,
                basePrefix: normalizedPrefix,
                conflictResolution: conflictResolution,
                existingItemNames: existingItemNames
            )
        }.value

        for item in scannedItems {
            let task = TransferTask(
                direction: .upload,
                connectionId: connection.id,
                connectionName: connection.name,
                bucket: bucket,
                key: item.s3Key,
                parentPrefix: normalizedPrefix,
                localURL: item.localURL,
                isEmptyFolderMarker: item.isEmptyFolder,
                contentType: item.contentType,
                isMultipart: !item.isEmptyFolder && item.size >= threshold,
                totalBytes: item.size
            )
            taskContexts[task.id] = TaskExecutionContext(
                destConnection: connection,
                destSecretKey: secretKey,
                destSessionToken: sessionToken,
                sourceConnection: nil,
                sourceSecretKey: nil
            )
            tasks.insert(task, at: 0)
        }

        scheduleNextTasks()
    }

    // MARK: - Enqueue Cross-Connection Copy (Streaming Download -> Upload)

    public func enqueueCrossConnectionCopy(
        payload: ObjectClipboard.Payload,
        destConnection: ConnectionProfile,
        destSecretKey: String,
        destSessionToken: String? = nil,
        destBucket: String,
        destPrefix: String,
        conflictResolution: UploadConflictResolution = .keepBoth,
        existingItemNames: Set<String> = []
    ) async {
        guard !payload.items.isEmpty, !destBucket.isEmpty else { return }
        isPreparingTasks = true
        defer { isPreparingTasks = false }

        let normalizedDestPrefix = ConnectionProfile.normalizedPrefix(destPrefix)
        let sourceService = S3Service(
            connection: payload.sourceConnection,
            secretKey: payload.sourceSecretKey,
            sessionToken: payload.sourceSessionToken,
            configurationOverride: configurationOverride
        )
        var mutableExisting = existingItemNames
        let threshold = multipartThresholdBytes

        for item in payload.items {
            let resolvedTopName: String
            if mutableExisting.contains(item.name) {
                switch conflictResolution {
                case .skip:
                    continue
                case .overwrite:
                    resolvedTopName = item.name
                case .keepBoth:
                    resolvedTopName = BrowserSession.uniqueCopyName(
                        for: item.name,
                        isFolder: item.isFolder,
                        existing: &mutableExisting
                    )
                }
            } else {
                resolvedTopName = item.name
                mutableExisting.insert(resolvedTopName)
            }

            if !item.isFolder {
                let destKey = "\(normalizedDestPrefix)\(resolvedTopName)"
                let tempFile = Self.makeStagingTempURL(fileName: resolvedTopName)
                let task = TransferTask(
                    direction: .crossCopy,
                    connectionId: destConnection.id,
                    connectionName: destConnection.name,
                    bucket: destBucket,
                    key: destKey,
                    parentPrefix: normalizedDestPrefix,
                    localURL: tempFile,
                    isEmptyFolderMarker: false,
                    contentType: Self.mimeType(forExtension: item.fileExtension),
                    sourceBucket: payload.sourceBucket,
                    sourceKey: item.key,
                    isMultipart: item.size >= threshold,
                    totalBytes: item.size
                )
                taskContexts[task.id] = TaskExecutionContext(
                    destConnection: destConnection,
                    destSecretKey: destSecretKey,
                    sourceConnection: payload.sourceConnection,
                    sourceSecretKey: payload.sourceSecretKey
                )
                tasks.insert(task, at: 0)
            } else {
                let targetFolderRoot = "\(normalizedDestPrefix)\(resolvedTopName)/"
                do {
                    let nested = try await sourceService.listAllObjectKeysRecursively(
                        bucket: payload.sourceBucket,
                        prefix: item.key
                    )
                    if nested.isEmpty {
                        let task = TransferTask(
                            direction: .crossCopy,
                            connectionId: destConnection.id,
                            connectionName: destConnection.name,
                            bucket: destBucket,
                            key: targetFolderRoot,
                            parentPrefix: normalizedDestPrefix,
                            localURL: URL(fileURLWithPath: "/"),
                            isEmptyFolderMarker: true,
                            contentType: "application/x-directory",
                            sourceBucket: payload.sourceBucket,
                            sourceKey: item.key
                        )
                        taskContexts[task.id] = TaskExecutionContext(
                            destConnection: destConnection,
                            destSecretKey: destSecretKey,
                            destSessionToken: destSessionToken,
                            sourceConnection: payload.sourceConnection,
                            sourceSecretKey: payload.sourceSecretKey,
                            sourceSessionToken: payload.sourceSessionToken
                        )
                        tasks.insert(task, at: 0)
                        continue
                    }

                    for child in nested {
                        let rel = child.key.hasPrefix(item.key) ? String(child.key.dropFirst(item.key.count)) : child.key
                        let destKey = targetFolderRoot + rel
                        let isMarker = child.key.hasSuffix("/") && child.size == 0
                        let tempFile = Self.makeStagingTempURL(fileName: (destKey as NSString).lastPathComponent)
                        let task = TransferTask(
                            direction: .crossCopy,
                            connectionId: destConnection.id,
                            connectionName: destConnection.name,
                            bucket: destBucket,
                            key: destKey,
                            parentPrefix: normalizedDestPrefix,
                            localURL: tempFile,
                            isEmptyFolderMarker: isMarker,
                            contentType: isMarker ? "application/x-directory" : Self.mimeType(forExtension: (destKey as NSString).pathExtension.lowercased()),
                            sourceBucket: payload.sourceBucket,
                            sourceKey: child.key,
                            isMultipart: !isMarker && child.size >= threshold,
                            totalBytes: child.size
                        )
                        taskContexts[task.id] = TaskExecutionContext(
                            destConnection: destConnection,
                            destSecretKey: destSecretKey,
                            destSessionToken: destSessionToken,
                            sourceConnection: payload.sourceConnection,
                            sourceSecretKey: payload.sourceSecretKey,
                            sourceSessionToken: payload.sourceSessionToken
                        )
                        tasks.insert(task, at: 0)
                    }
                } catch {
                    let failedTask = TransferTask(
                        direction: .crossCopy,
                        connectionId: destConnection.id,
                        connectionName: destConnection.name,
                        bucket: destBucket,
                        key: targetFolderRoot,
                        parentPrefix: normalizedDestPrefix,
                        localURL: FileManager.default.temporaryDirectory.appendingPathComponent("s3client-expansion-placeholder"),
                        isDirectoryExpansionTask: true,
                        sourceBucket: payload.sourceBucket,
                        sourceKey: item.key,
                        status: .failed("展开跨连接目录失败: \(error.localizedDescription)")
                    )
                    taskContexts[failedTask.id] = TaskExecutionContext(
                        destConnection: destConnection,
                        destSecretKey: destSecretKey,
                        destSessionToken: destSessionToken,
                        sourceConnection: payload.sourceConnection,
                        sourceSecretKey: payload.sourceSecretKey,
                        sourceSessionToken: payload.sourceSessionToken,
                        retryFolderItem: item,
                        retryConflictResolution: conflictResolution,
                        retryExistingNames: existingItemNames
                    )
                    tasks.insert(failedTask, at: 0)
                }
            }
        }

        scheduleNextTasks()
    }

    // MARK: - Enqueue Downloads (Single File Save-As or Multi/Recursive Folder)

    public func enqueueDownload(
        items: [S3ObjectItem],
        destinationURL: URL,
        isSingleFileSaveAs: Bool,
        connection: ConnectionProfile,
        secretKey: String,
        sessionToken: String? = nil,
        bucket: String,
        currentPrefix: String
    ) async {
        guard !items.isEmpty, !bucket.isEmpty else { return }
        isPreparingTasks = true
        defer { isPreparingTasks = false }

        let normalizedCurrentPrefix = ConnectionProfile.normalizedPrefix(currentPrefix)

        if isSingleFileSaveAs, items.count == 1, let single = items.first, !single.isFolder {
            let task = TransferTask(
                direction: .download,
                connectionId: connection.id,
                connectionName: connection.name,
                bucket: bucket,
                key: single.key,
                parentPrefix: normalizedCurrentPrefix,
                localURL: destinationURL,
                totalBytes: single.size
            )
            taskContexts[task.id] = TaskExecutionContext(
                destConnection: connection,
                destSecretKey: secretKey,
                destSessionToken: sessionToken,
                sourceConnection: nil,
                sourceSecretKey: nil
            )
            tasks.insert(task, at: 0)
            scheduleNextTasks()
            return
        }

        let service = S3Service(
            connection: connection,
            secretKey: secretKey,
            sessionToken: sessionToken,
            configurationOverride: configurationOverride
        )

        for item in items {
            if item.isFolder {
                do {
                    let nested = try await service.listAllObjectKeysRecursively(bucket: bucket, prefix: item.key)
                    for child in nested {
                        let relative = Self.relativePath(for: child.key, stripping: normalizedCurrentPrefix)
                        if child.key.hasSuffix("/") && child.size == 0 {
                            if !relative.isEmpty {
                                if let localDir = Self.safeDestinationURL(under: destinationURL, relativePath: relative, isDirectory: true) {
                                    try? FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
                                } else {
                                    let blockedTask = TransferTask(
                                        direction: .download,
                                        connectionId: connection.id,
                                        connectionName: connection.name,
                                        bucket: bucket,
                                        key: child.key,
                                        parentPrefix: normalizedCurrentPrefix,
                                        localURL: destinationURL,
                                        isEmptyFolderMarker: true,
                                        status: .failed("目录路径越界或包含非法符号链接: \(child.key)")
                                    )
                                    taskContexts[blockedTask.id] = TaskExecutionContext(
                                        destConnection: connection,
                                        destSecretKey: secretKey,
                                        destSessionToken: sessionToken,
                                        sourceConnection: nil,
                                        sourceSecretKey: nil
                                    )
                                    tasks.insert(blockedTask, at: 0)
                                }
                            }
                            continue
                        }

                        guard !relative.isEmpty else { continue }
                        guard let localDest = Self.safeDestinationURL(under: destinationURL, relativePath: relative, isDirectory: false) else {
                            let blockedTask = TransferTask(
                                direction: .download,
                                connectionId: connection.id,
                                connectionName: connection.name,
                                bucket: bucket,
                                key: child.key,
                                parentPrefix: normalizedCurrentPrefix,
                                localURL: destinationURL,
                                totalBytes: child.size,
                                status: .failed("文件路径越界或包含非法符号链接: \(child.key)")
                            )
                            taskContexts[blockedTask.id] = TaskExecutionContext(
                                destConnection: connection,
                                destSecretKey: secretKey,
                                destSessionToken: sessionToken,
                                sourceConnection: nil,
                                sourceSecretKey: nil
                            )
                            tasks.insert(blockedTask, at: 0)
                            continue
                        }
                        let task = TransferTask(
                            direction: .download,
                            connectionId: connection.id,
                            connectionName: connection.name,
                            bucket: bucket,
                            key: child.key,
                            parentPrefix: normalizedCurrentPrefix,
                            localURL: localDest,
                            totalBytes: child.size
                        )
                        taskContexts[task.id] = TaskExecutionContext(
                            destConnection: connection,
                            destSecretKey: secretKey,
                            destSessionToken: sessionToken,
                            sourceConnection: nil,
                            sourceSecretKey: nil
                        )
                        tasks.insert(task, at: 0)
                    }
                } catch {
                    let failedTask = TransferTask(
                        direction: .download,
                        connectionId: connection.id,
                        connectionName: connection.name,
                        bucket: bucket,
                        key: item.key,
                        parentPrefix: normalizedCurrentPrefix,
                        localURL: destinationURL,
                        isDirectoryExpansionTask: true,
                        status: .failed("展开目录失败: \(error.localizedDescription)")
                    )
                    taskContexts[failedTask.id] = TaskExecutionContext(
                        destConnection: connection,
                        destSecretKey: secretKey,
                        destSessionToken: sessionToken,
                        sourceConnection: nil,
                        sourceSecretKey: nil,
                        retryFolderItem: item
                    )
                    tasks.insert(failedTask, at: 0)
                }
            } else {
                let relative = Self.relativePath(for: item.key, stripping: normalizedCurrentPrefix)
                let fallbackName = (item.key as NSString).lastPathComponent
                let safeRel = relative.isEmpty ? fallbackName : relative
                guard let localDest = Self.safeDestinationURL(under: destinationURL, relativePath: safeRel, isDirectory: false) else {
                    let blockedTask = TransferTask(
                        direction: .download,
                        connectionId: connection.id,
                        connectionName: connection.name,
                        bucket: bucket,
                        key: item.key,
                        parentPrefix: normalizedCurrentPrefix,
                        localURL: destinationURL,
                        totalBytes: item.size,
                        status: .failed("文件路径越界或包含非法符号链接: \(item.key)")
                    )
                    taskContexts[blockedTask.id] = TaskExecutionContext(
                        destConnection: connection,
                        destSecretKey: secretKey,
                        destSessionToken: sessionToken,
                        sourceConnection: nil,
                        sourceSecretKey: nil
                    )
                    tasks.insert(blockedTask, at: 0)
                    continue
                }
                let task = TransferTask(
                    direction: .download,
                    connectionId: connection.id,
                    connectionName: connection.name,
                    bucket: bucket,
                    key: item.key,
                    parentPrefix: normalizedCurrentPrefix,
                    localURL: localDest,
                    totalBytes: item.size
                )
                taskContexts[task.id] = TaskExecutionContext(
                    destConnection: connection,
                    destSecretKey: secretKey,
                    destSessionToken: sessionToken,
                    sourceConnection: nil,
                    sourceSecretKey: nil
                )
                tasks.insert(task, at: 0)
            }
        }

        scheduleNextTasks()
    }

    // MARK: - Task Control

    public func cancelTask(_ id: UUID) {
        activeAttemptIds.removeValue(forKey: id)
        if let handle = runningHandles[id] {
            handle.cancel()
            runningHandles.removeValue(forKey: id)
        }
        if let idx = tasks.firstIndex(where: { $0.id == id }) {
            if !tasks[idx].status.isFinished {
                tasks[idx].status = .cancelled
                tasks[idx].bytesPerSecond = 0
            }
        }
        lastSpeedSamples.removeValue(forKey: id)
        scheduleNextTasks()
    }

    public func retryTask(_ id: UUID) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        let task = tasks[idx]
        if task.isDirectoryExpansionTask {
            guard let context = taskContexts[id], let folderItem = context.retryFolderItem else { return }
            tasks.remove(at: idx)
            taskContexts.removeValue(forKey: id)
            lastSpeedSamples.removeValue(forKey: id)
            activeAttemptIds.removeValue(forKey: id)
            runningHandles[id]?.cancel()
            runningHandles.removeValue(forKey: id)

            switch task.direction {
            case .download:
                Task { [weak self] in
                    await self?.enqueueDownload(
                        items: [folderItem],
                        destinationURL: task.localURL,
                        isSingleFileSaveAs: false,
                        connection: context.destConnection,
                        secretKey: context.destSecretKey,
                        sessionToken: context.destSessionToken,
                        bucket: task.bucket,
                        currentPrefix: task.parentPrefix
                    )
                }
            case .crossCopy:
                guard let srcConn = context.sourceConnection,
                      let srcSecret = context.sourceSecretKey,
                      let srcBucket = task.sourceBucket
                else { return }
                let payload = ObjectClipboard.Payload(
                    sourceConnection: srcConn,
                    sourceSecretKey: srcSecret,
                    sourceSessionToken: context.sourceSessionToken,
                    sourceBucket: srcBucket,
                    sourcePrefix: BrowserSession.parentPrefix(of: folderItem.key),
                    items: [folderItem]
                )
                Task { [weak self] in
                    await self?.enqueueCrossConnectionCopy(
                        payload: payload,
                        destConnection: context.destConnection,
                        destSecretKey: context.destSecretKey,
                        destSessionToken: context.destSessionToken,
                        destBucket: task.bucket,
                        destPrefix: task.parentPrefix,
                        conflictResolution: context.retryConflictResolution ?? .overwrite,
                        existingItemNames: context.retryExistingNames ?? []
                    )
                }
            case .upload:
                break
            }
            return
        }

        if let existingHandle = runningHandles.removeValue(forKey: id) {
            existingHandle.cancel()
        }
        activeAttemptIds.removeValue(forKey: id)
        tasks[idx].status = .queued
        tasks[idx].transferredBytes = 0
        tasks[idx].bytesPerSecond = 0
        lastSpeedSamples.removeValue(forKey: id)
        scheduleNextTasks()
    }

    public func clearFinishedTasks() {
        let finishedIds = tasks.filter { $0.status.isFinished }.map(\.id)
        for id in finishedIds {
            taskContexts.removeValue(forKey: id)
            lastSpeedSamples.removeValue(forKey: id)
            activeAttemptIds.removeValue(forKey: id)
        }
        tasks.removeAll { $0.status.isFinished }
    }

    // MARK: - Scheduler

    private func scheduleNextTasks() {
        while runningHandles.count < maxConcurrent {
            guard let nextTask = tasks.last(where: { $0.status == .queued }) else {
                break
            }
            startTask(nextTask)
        }
    }

    private func startTask(_ task: TransferTask) {
        guard !task.isDirectoryExpansionTask,
              let idx = tasks.firstIndex(where: { $0.id == task.id }),
              let context = taskContexts[task.id]
        else { return }

        let attemptId = UUID()
        activeAttemptIds[task.id] = attemptId
        tasks[idx].status = .inProgress
        tasks[idx].transferredBytes = 0
        tasks[idx].bytesPerSecond = 0
        lastSpeedSamples[task.id] = (0, CFAbsoluteTimeGetCurrent())

        let destService = S3Service(
            connection: context.destConnection,
            secretKey: context.destSecretKey,
            sessionToken: context.destSessionToken,
            configurationOverride: configurationOverride,
            multipartThresholdBytes: multipartThresholdBytes,
            multipartChunkBytes: multipartChunkBytes
        )

        let handle = Task { [weak self] in
            guard let self else { return }
            do {
                switch task.direction {
                case .upload:
                    if task.isEmptyFolderMarker {
                        try await destService.createFolder(bucket: task.bucket, folderKey: task.key)
                    } else {
                        try await destService.uploadFile(
                            localURL: task.localURL,
                            bucket: task.bucket,
                            key: task.key,
                            contentType: task.contentType
                        ) { [weak self] sent, total in
                            Task { @MainActor [weak self] in
                                self?.updateProgress(taskId: task.id, attemptId: attemptId, transferred: sent, total: total)
                            }
                        }
                    }
                    await MainActor.run {
                        self.markCompleted(
                            taskId: task.id,
                            attemptId: attemptId,
                            notifyUpload: {
                                self.onUploadCompleted?(task.connectionId, task.bucket, task.parentPrefix)
                            }
                        )
                    }

                case .download:
                    try await destService.downloadFile(
                        bucket: task.bucket,
                        key: task.key,
                        destinationURL: task.localURL
                    ) { [weak self] written, total in
                        Task { @MainActor [weak self] in
                            self?.updateProgress(taskId: task.id, attemptId: attemptId, transferred: written, total: total)
                        }
                    }
                    await MainActor.run {
                        self.markCompleted(taskId: task.id, attemptId: attemptId)
                    }

                case .crossCopy:
                    if task.isEmptyFolderMarker {
                        try await destService.createFolder(bucket: task.bucket, folderKey: task.key)
                    } else {
                        guard let srcConn = context.sourceConnection,
                              let srcSecret = context.sourceSecretKey,
                              let srcBucket = task.sourceBucket,
                              let srcKey = task.sourceKey
                        else {
                            throw S3Error.invalidEndpoint("跨连接复制上下文缺失")
                        }
                        let srcService = S3Service(
                            connection: srcConn,
                            secretKey: srcSecret,
                            sessionToken: context.sourceSessionToken,
                            configurationOverride: configurationOverride
                        )
                        let stagingDir = task.localURL.deletingLastPathComponent()
                        defer {
                            if Self.isOwnedStagingDirectory(stagingDir) {
                                try? FileManager.default.removeItem(at: stagingDir)
                            }
                        }

                        // First half (0...50%): download from source cluster
                        try await srcService.downloadFile(
                            bucket: srcBucket,
                            key: srcKey,
                            destinationURL: task.localURL
                        ) { [weak self] written, total in
                            Task { @MainActor [weak self] in
                                let effectiveTotal = max(1, total)
                                self?.updateProgress(taskId: task.id, attemptId: attemptId, transferred: written / 2, total: effectiveTotal)
                            }
                        }

                        // Second half (50%...100%): upload to destination cluster
                        try await destService.uploadFile(
                            localURL: task.localURL,
                            bucket: task.bucket,
                            key: task.key,
                            contentType: task.contentType
                        ) { [weak self] sent, total in
                            Task { @MainActor [weak self] in
                                let effectiveTotal = max(1, total)
                                self?.updateProgress(
                                    taskId: task.id,
                                    attemptId: attemptId,
                                    transferred: (effectiveTotal / 2) + (sent / 2),
                                    total: effectiveTotal
                                )
                            }
                        }
                    }

                    await MainActor.run {
                        self.markCompleted(
                            taskId: task.id,
                            attemptId: attemptId,
                            notifyUpload: {
                                self.onUploadCompleted?(task.connectionId, task.bucket, task.parentPrefix)
                            }
                        )
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.markCancelled(taskId: task.id, attemptId: attemptId)
                }
            } catch {
                await MainActor.run {
                    self.markFailed(taskId: task.id, attemptId: attemptId, message: error.localizedDescription)
                }
            }
        }

        runningHandles[task.id] = handle
    }

    private func updateProgress(taskId: UUID, attemptId: UUID, transferred: Int64, total: Int64) {
        guard activeAttemptIds[taskId] == attemptId,
              let idx = tasks.firstIndex(where: { $0.id == taskId }),
              tasks[idx].status == .inProgress
        else { return }

        tasks[idx].transferredBytes = transferred
        if total > 0 {
            tasks[idx].totalBytes = total
        }

        let now = CFAbsoluteTimeGetCurrent()
        if let prev = lastSpeedSamples[taskId] {
            let dt = now - prev.timestamp
            if dt >= 0.25 {
                let deltaBytes = max(0, transferred - prev.bytes)
                let instantSpeed = Double(deltaBytes) / dt
                let oldSpeed = tasks[idx].bytesPerSecond
                tasks[idx].bytesPerSecond = oldSpeed > 0 ? (oldSpeed * 0.4 + instantSpeed * 0.6) : instantSpeed
                lastSpeedSamples[taskId] = (transferred, now)
            }
        } else {
            lastSpeedSamples[taskId] = (transferred, now)
        }
    }

    private func markCompleted(taskId: UUID, attemptId: UUID, notifyUpload: (() -> Void)? = nil) {
        guard activeAttemptIds[taskId] == attemptId else { return }
        activeAttemptIds.removeValue(forKey: taskId)
        runningHandles.removeValue(forKey: taskId)
        lastSpeedSamples.removeValue(forKey: taskId)
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            tasks[idx].status = .completed
            tasks[idx].transferredBytes = tasks[idx].totalBytes
            tasks[idx].bytesPerSecond = 0
        }
        notifyUpload?()
        scheduleNextTasks()
    }

    private func markCancelled(taskId: UUID, attemptId: UUID) {
        guard activeAttemptIds[taskId] == attemptId else { return }
        activeAttemptIds.removeValue(forKey: taskId)
        runningHandles.removeValue(forKey: taskId)
        lastSpeedSamples.removeValue(forKey: taskId)
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            tasks[idx].status = .cancelled
            tasks[idx].bytesPerSecond = 0
        }
        scheduleNextTasks()
    }

    private func markFailed(taskId: UUID, attemptId: UUID, message: String) {
        guard activeAttemptIds[taskId] == attemptId else { return }
        activeAttemptIds.removeValue(forKey: taskId)
        runningHandles.removeValue(forKey: taskId)
        lastSpeedSamples.removeValue(forKey: taskId)
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            tasks[idx].status = .failed(message)
            tasks[idx].bytesPerSecond = 0
        }
        scheduleNextTasks()
    }

    // MARK: - Local File & Relative Path Helpers

    private struct ScannedUploadItem: Sendable {
        let localURL: URL
        let s3Key: String
        let size: Int64
        let isEmptyFolder: Bool
        let contentType: String?
    }

    private nonisolated static func scanLocalURLsForUpload(
        urls: [URL],
        basePrefix: String,
        conflictResolution: UploadConflictResolution,
        existingItemNames: Set<String>
    ) -> [ScannedUploadItem] {
        let fm = FileManager.default
        var results: [ScannedUploadItem] = []
        var mutableExisting = existingItemNames

        for url in urls {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }

            let originalName = url.lastPathComponent
            if originalName == ".DS_Store" { continue }

            let resolvedTopName: String
            if mutableExisting.contains(originalName) {
                switch conflictResolution {
                case .skip:
                    continue
                case .overwrite:
                    resolvedTopName = originalName
                case .keepBoth:
                    resolvedTopName = uniqueName(for: originalName, isDirectory: isDirectory.boolValue, existing: &mutableExisting)
                }
            } else {
                resolvedTopName = originalName
                mutableExisting.insert(resolvedTopName)
            }

            if !isDirectory.boolValue {
                let size = fileSize(at: url)
                let mime = mimeType(for: url)
                results.append(ScannedUploadItem(
                    localURL: url,
                    s3Key: "\(basePrefix)\(resolvedTopName)",
                    size: size,
                    isEmptyFolder: false,
                    contentType: mime
                ))
                continue
            }

            // Directory: recursively scan files and track empty directories
            let rootBasePath = url.standardizedFileURL.path
            var dirHasContent: Set<String> = []
            var discoveredDirs: [(path: String, s3Key: String)] = [
                (rootBasePath, "\(basePrefix)\(resolvedTopName)/")
            ]

            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
            if let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: keys,
                options: [],
                errorHandler: nil
            ) {
                for case let itemURL as URL in enumerator {
                    let name = itemURL.lastPathComponent
                    if name == ".DS_Store" { continue }

                    let values = try? itemURL.resourceValues(forKeys: Set(keys))
                    let isDir = values?.isDirectory ?? false
                    let itemPath = itemURL.standardizedFileURL.path

                    var rel = itemPath
                    if rel.hasPrefix(rootBasePath) {
                        rel = String(rel.dropFirst(rootBasePath.count))
                    }
                    while rel.hasPrefix("/") { rel.removeFirst() }
                    guard !rel.isEmpty else { continue }

                    let parentPath = itemURL.deletingLastPathComponent().standardizedFileURL.path
                    dirHasContent.insert(parentPath)

                    if isDir {
                        let folderKey = "\(basePrefix)\(resolvedTopName)/\(rel)/"
                        discoveredDirs.append((itemPath, folderKey))
                    } else {
                        let size = Int64(values?.fileSize ?? 0)
                        let mime = mimeType(for: itemURL)
                        results.append(ScannedUploadItem(
                            localURL: itemURL,
                            s3Key: "\(basePrefix)\(resolvedTopName)/\(rel)",
                            size: size,
                            isEmptyFolder: false,
                            contentType: mime
                        ))
                    }
                }
            }

            // Add empty folder markers for directories containing no files or subdirectories
            for dir in discoveredDirs where !dirHasContent.contains(dir.path) {
                results.append(ScannedUploadItem(
                    localURL: url,
                    s3Key: dir.s3Key,
                    size: 0,
                    isEmptyFolder: true,
                    contentType: "application/x-directory"
                ))
            }
        }

        return results
    }

    private nonisolated static func uniqueName(for rawName: String, isDirectory: Bool, existing: inout Set<String>) -> String {
        if !existing.contains(rawName) {
            existing.insert(rawName)
            return rawName
        }
        let base: String
        let ext: String
        if !isDirectory, let dot = rawName.lastIndex(of: "."), dot != rawName.startIndex {
            base = String(rawName[..<dot])
            ext = String(rawName[dot...])
        } else {
            base = rawName
            ext = ""
        }
        var index = 1
        while true {
            let candidate = "\(base) (\(index))\(ext)"
            if !existing.contains(candidate) {
                existing.insert(candidate)
                return candidate
            }
            index += 1
        }
    }

    private nonisolated static func makeStagingTempURL(fileName: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("s3client-crosscopy-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = fileName.isEmpty ? "object.bin" : fileName
        return dir.appendingPathComponent(safe, isDirectory: false)
    }

    private nonisolated static func fileSize(at url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private nonisolated static func mimeType(for url: URL) -> String? {
        mimeType(forExtension: url.pathExtension)
    }

    private nonisolated static func mimeType(forExtension ext: String) -> String {
        guard !ext.isEmpty else { return "application/octet-stream" }
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    public nonisolated static func isOwnedStagingDirectory(_ dirURL: URL) -> Bool {
        let tempRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let tempPrefix = tempRoot.hasSuffix("/") ? tempRoot : tempRoot + "/"
        let resolvedDir = dirURL.resolvingSymlinksInPath().standardizedFileURL.path
        return resolvedDir.hasPrefix(tempPrefix) && dirURL.lastPathComponent.hasPrefix("s3client-crosscopy-")
    }

    public nonisolated static func safeDestinationURL(under rootDir: URL, relativePath: String, isDirectory: Bool) -> URL? {
        let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty,
              !trimmed.contains("\0"),
              !trimmed.contains("\\")
        else { return nil }

        let components = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
            return nil
        }

        let baseStandardized = rootDir.standardizedFileURL.path
        let basePrefix = baseStandardized.hasSuffix("/") ? baseStandardized : baseStandardized + "/"
        let candidate = rootDir.appendingPathComponent(trimmed, isDirectory: isDirectory)
        let candStandardized = candidate.standardizedFileURL.path
        guard candStandardized.hasPrefix(basePrefix) else { return nil }

        let resolvedRoot = rootDir.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedRootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        let fm = FileManager.default
        var probe = candidate.deletingLastPathComponent()
        while probe.standardizedFileURL.path.count >= baseStandardized.count {
            if fm.fileExists(atPath: probe.path) {
                let resolvedProbe = probe.resolvingSymlinksInPath().standardizedFileURL.path
                if resolvedProbe != resolvedRoot && !resolvedProbe.hasPrefix(resolvedRootPrefix) {
                    return nil
                }
                break
            }
            let parent = probe.deletingLastPathComponent()
            if parent == probe { break }
            probe = parent
        }
        if fm.fileExists(atPath: candidate.path) {
            let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL.path
            if resolvedCandidate != resolvedRoot && !resolvedCandidate.hasPrefix(resolvedRootPrefix) {
                return nil
            }
        }
        return candidate
    }

    private nonisolated static func relativePath(for fullKey: String, stripping basePrefix: String) -> String {
        var rel = fullKey
        if !basePrefix.isEmpty && rel.hasPrefix(basePrefix) {
            rel = String(rel.dropFirst(basePrefix.count))
        }
        while rel.hasPrefix("/") {
            rel.removeFirst()
        }
        return rel
    }
}
