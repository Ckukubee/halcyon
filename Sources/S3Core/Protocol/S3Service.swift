import Foundation

/// High-performance native S3 client service built on URLSession + AWSV4Signer.
public final class S3Service: @unchecked Sendable {
    public static let maxPreviewImageBytes: Int64 = 10 * 1024 * 1024 // 10 MB
    public static let maxPreviewTextBytes: Int64 = 512 * 1024       // 512 KB
    public static let maxAutoQuickLookBytes: Int64 = 30 * 1024 * 1024 // 30 MB

    public let connection: ConnectionProfile
    private let secretKey: String
    private let sessionToken: String?
    private let session: URLSession
    private let delegate: S3SessionDelegate
    private let routeLock = NSLock()
    private var bucketRouteOverrides: [String: (endpoint: String, region: String)] = [:]
    public let multipartThresholdBytes: Int64
    public let multipartChunkBytes: Int

    public init(
        connection: ConnectionProfile,
        secretKey: String,
        sessionToken: String? = nil,
        configurationOverride: URLSessionConfiguration? = nil,
        multipartThresholdBytes: Int64 = 32 * 1024 * 1024,
        multipartChunkBytes: Int = 8 * 1024 * 1024
    ) {
        self.connection = connection
        self.secretKey = secretKey
        let trimmedToken = sessionToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sessionToken = (trimmedToken?.isEmpty == false) ? trimmedToken : nil
        self.multipartThresholdBytes = max(1024, multipartThresholdBytes)
        self.multipartChunkBytes = max(1024, multipartChunkBytes)
        self.delegate = S3SessionDelegate(allowInsecureSSL: connection.allowInsecureSSL)

        let config = configurationOverride ?? URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 60 * 6 // 6 hours for large transfers
        config.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: config, delegate: self.delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Connection Testing & Listing

    /// Tests connectivity and credentials. Uses `ListObjectsV2(maxKeys: 1)` if `defaultBucket` is set,
    /// otherwise calls `ListBuckets`.
    public func testConnection() async throws -> String {
        if !connection.defaultBucket.isEmpty {
            _ = try await listObjectsV2(
                bucket: connection.defaultBucket,
                prefix: connection.defaultPrefix,
                delimiter: "/",
                maxKeys: 1
            )
            return "连接成功，已验证可访问 Bucket「\(connection.defaultBucket)」"
        } else {
            let buckets = try await listBuckets()
            return "连接成功，共发现 \(buckets.count) 个 Bucket"
        }
    }

    public func listBuckets() async throws -> [S3Bucket] {
        let (data, response) = try await performDataRequest(
            method: "GET",
            bucket: nil,
            key: nil,
            queryItems: []
        )
        try validateHTTPResponse(response, data: data)
        return try S3XMLParser.parseBuckets(data)
    }

    public func listObjectsV2(
        bucket: String,
        prefix: String,
        delimiter: String? = "/",
        maxKeys: Int = 500,
        continuationToken: String? = nil
    ) async throws -> ListObjectsPage {
        var query: [(String, String)] = [
            ("list-type", "2"),
            ("max-keys", "\(maxKeys)"),
            ("encoding-type", "url")
        ]
        if !prefix.isEmpty {
            query.append(("prefix", prefix))
        }
        if let delimiter, !delimiter.isEmpty {
            query.append(("delimiter", delimiter))
        }
        if let continuationToken, !continuationToken.isEmpty {
            query.append(("continuation-token", continuationToken))
        }

        let (data, response) = try await performDataRequest(
            method: "GET",
            bucket: bucket,
            key: nil,
            queryItems: query
        )
        try validateHTTPResponse(response, data: data)
        return try S3XMLParser.parseListObjectsV2(data, currentPrefix: prefix)
    }

    /// Recursively lists every object under a prefix (without delimiter) across all pages.
    public func listAllObjectKeysRecursively(bucket: String, prefix: String) async throws -> [S3ObjectItem] {
        var allItems: [S3ObjectItem] = []
        var token: String? = nil

        repeat {
            try Task.checkCancellation()
            var query: [(String, String)] = [
                ("list-type", "2"),
                ("max-keys", "1000"),
                ("encoding-type", "url")
            ]
            if !prefix.isEmpty {
                query.append(("prefix", prefix))
            }
            if let token {
                query.append(("continuation-token", token))
            }

            let (data, response) = try await performDataRequest(
                method: "GET",
                bucket: bucket,
                key: nil,
                queryItems: query
            )
            try validateHTTPResponse(response, data: data)

            // Parse with empty currentPrefix so full keys stay intact, and don't collapse folders
            let page = try S3XMLParser.parseListObjectsV2(data, currentPrefix: "")
            allItems.append(contentsOf: page.files)
            allItems.append(contentsOf: page.folders)
            token = page.isTruncated ? page.nextContinuationToken : nil
        } while token != nil

        return allItems
    }

    /// Returns true if at least one object (including a 0-byte directory marker matching `prefix`)
    /// exists under `prefix`. Uses `ListObjectsV2` with `max-keys=1` and empty `currentPrefix`
    /// so no `HeadObject` / `s3:GetObject` permission is required.
    public func hasAnyObject(bucket: String, prefix: String) async throws -> Bool {
        var query: [(String, String)] = [
            ("list-type", "2"),
            ("max-keys", "1"),
            ("encoding-type", "url")
        ]
        if !prefix.isEmpty {
            query.append(("prefix", prefix))
        }
        let (data, response) = try await performDataRequest(
            method: "GET",
            bucket: bucket,
            key: nil,
            queryItems: query
        )
        try validateHTTPResponse(response, data: data)
        let page = try S3XMLParser.parseListObjectsV2(data, currentPrefix: "")
        return !page.files.isEmpty || !page.folders.isEmpty
    }

    // MARK: - Folder Creation & Metadata & Preview

    public func createFolder(bucket: String, folderKey: String) async throws {
        let normalizedKey = folderKey.hasSuffix("/") ? folderKey : "\(folderKey)/"
        let (data, response) = try await performDataRequest(
            method: "PUT",
            bucket: bucket,
            key: normalizedKey,
            queryItems: [],
            headers: ["Content-Type": "application/x-directory"],
            body: Data()
        )
        try validateHTTPResponse(response, data: data)
    }

    public func headObject(bucket: String, key: String) async throws -> S3ObjectMetadata {
        let (data, response) = try await performDataRequest(
            method: "HEAD",
            bucket: bucket,
            key: key,
            queryItems: []
        )
        try validateHTTPResponse(response, data: data)

        var contentLength: Int64 = 0
        var contentType = "application/octet-stream"
        var etag: String?
        var lastModified: Date?
        var userMeta: [String: String] = [:]

        for (rawHeaderKey, rawHeaderValue) in response.allHeaderFields {
            guard let k = rawHeaderKey as? String, let v = rawHeaderValue as? String else { continue }
            let lower = k.lowercased()
            switch lower {
            case "content-length":
                contentLength = Int64(v) ?? 0
            case "content-type":
                contentType = v
            case "etag":
                etag = v.replacingOccurrences(of: "\"", with: "")
            case "last-modified":
                lastModified = S3XMLParser.parseDate(v)
            default:
                if lower.hasPrefix("x-amz-meta-") {
                    let metaName = String(lower.dropFirst("x-amz-meta-".count))
                    userMeta[metaName] = v
                }
            }
        }

        return S3ObjectMetadata(
            key: key,
            contentLength: contentLength,
            contentType: contentType,
            etag: etag,
            lastModified: lastModified,
            userMetadata: userMeta
        )
    }

    public func fetchPreview(
        item: S3ObjectItem,
        bucket: String,
        cacheManager: PreviewCacheManager = .shared,
        forceDownloadLargeFile: Bool = false,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> S3PreviewContent {
        if item.isFolder {
            return .unsupported(reason: "文件夹不支持预览")
        }

        if item.isImagePreviewable {
            if item.size > Self.maxPreviewImageBytes {
                return .unsupported(reason: "图片体积 (\(item.formattedSize)) 超过 10 MB 预览上限，请下载后查看。")
            }
            let (data, response) = try await performDataRequest(
                method: "GET",
                bucket: bucket,
                key: item.key,
                queryItems: []
            )
            try validateHTTPResponse(response, data: data)
            return .image(data)
        }

        if item.isQuickLookPreviewable {
            if let cachedURL = cacheManager.existingCachedFile(connectionId: connection.id, bucket: bucket, item: item) {
                return .quickLookFile(cachedURL)
            }
            if !forceDownloadLargeFile && item.size > Self.maxAutoQuickLookBytes {
                return .deferredQuickLook(totalSize: item.size)
            }
            let destURL = cacheManager.cachedFileURL(connectionId: connection.id, bucket: bucket, item: item)
            try await downloadFile(
                bucket: bucket,
                key: item.key,
                destinationURL: destURL,
                onProgress: onProgress ?? { _, _ in }
            )
            cacheManager.enforceLimitIfNeeded()
            return .quickLookFile(destURL)
        }

        if item.isTextPreviewable || item.size <= 64 * 1024 {
            let needsRange = item.size > Self.maxPreviewTextBytes
            var headers: [String: String] = [:]
            if needsRange {
                headers["Range"] = "bytes=0-\(Self.maxPreviewTextBytes - 1)"
            }
            let (data, response) = try await performDataRequest(
                method: "GET",
                bucket: bucket,
                key: item.key,
                queryItems: [],
                headers: headers
            )
            try validateHTTPResponse(response, data: data, acceptedCodes: Set([200, 206]))

            // If file is binary and not explicitly a known text extension, avoid garbled output
            if !item.isTextPreviewable && looksBinary(data) {
                return .unsupported(reason: "该文件为二进制格式，请下载后使用本地程序打开。")
            }

            let strictUTF8 = String(data: data, encoding: .utf8)
            let isLossy = (strictUTF8 == nil)
            let text = strictUTF8 ?? String(decoding: data, as: UTF8.self)
            let isTruncated = needsRange || Int64(data.count) < item.size
            return .text(content: text, isTruncated: isTruncated, totalSize: item.size, isLossyDecoded: isLossy)
        }

        return .unsupported(reason: "该文件类型暂不支持在线预览，请下载到本地查看。")
    }

    /// Ensures any non-folder object is cached locally so macOS Quick Look Panel can display it.
    public func fetchQuickLookFileURL(
        item: S3ObjectItem,
        bucket: String,
        cacheManager: PreviewCacheManager = .shared,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> URL {
        if let cachedURL = cacheManager.existingCachedFile(connectionId: connection.id, bucket: bucket, item: item) {
            return cachedURL
        }
        let destURL = cacheManager.cachedFileURL(connectionId: connection.id, bucket: bucket, item: item)
        try await downloadFile(
            bucket: bucket,
            key: item.key,
            destinationURL: destURL,
            onProgress: onProgress ?? { _, _ in }
        )
        cacheManager.enforceLimitIfNeeded()
        return destURL
    }

    public func generatePresignedURL(bucket: String, key: String, expiresIn: Int) throws -> URL {
        let route = effectiveEndpointAndRegion(for: bucket, isListBuckets: false)
        return try AWSV4Signer.presignURL(
            endpoint: route.endpoint,
            bucket: bucket,
            key: key,
            accessKey: connection.accessKey,
            secretKey: secretKey,
            region: route.region,
            forcePathStyle: connection.forcePathStyle,
            expiresIn: expiresIn,
            sessionToken: sessionToken
        )
    }

    // MARK: - Inline Data Put & Server-Side Copy

    public func putObjectData(
        _ data: Data,
        bucket: String,
        key: String,
        contentType: String,
        userMetadata: [String: String] = [:]
    ) async throws {
        var headers: [String: String] = [
            "Content-Type": contentType.isEmpty ? "application/octet-stream" : contentType
        ]
        for (metaKey, metaValue) in userMetadata {
            let trimmedKey = metaKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { continue }
            let headerKey = trimmedKey.lowercased().hasPrefix("x-amz-meta-")
                ? trimmedKey.lowercased()
                : "x-amz-meta-\(trimmedKey.lowercased())"
            headers[headerKey] = metaValue
        }
        let (respData, response) = try await performDataRequest(
            method: "PUT",
            bucket: bucket,
            key: key,
            queryItems: [],
            headers: headers,
            body: data
        )
        try validateHTTPResponse(response, data: respData)
    }

    public func copyObject(
        sourceBucket: String,
        sourceKey: String,
        destinationBucket: String,
        destinationKey: String
    ) async throws {
        let encodedBucket = AWSV4Signer.s3URIComponentEncode(sourceBucket, encodeSlash: true)
        var cleanedKey = sourceKey
        while cleanedKey.hasPrefix("/") {
            cleanedKey.removeFirst()
        }
        let encodedKey = AWSV4Signer.s3URIComponentEncode(cleanedKey, encodeSlash: false)
        let copySource = "/\(encodedBucket)/\(encodedKey)"

        let (data, response) = try await performDataRequest(
            method: "PUT",
            bucket: destinationBucket,
            key: destinationKey,
            queryItems: [],
            headers: ["x-amz-copy-source": copySource],
            body: Data()
        )
        try validateHTTPResponse(response, data: data)
        try S3XMLParser.validateExpectedRootElement(data, expectedRootName: "CopyObjectResult")
    }

    // MARK: - Streaming Upload, Multipart Upload & Download

    public func uploadFile(
        localURL: URL,
        bucket: String,
        key: String,
        contentType: String?,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void
    ) async throws {
        let attrs = try? FileManager.default.attributesOfItem(atPath: localURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        if fileSize >= multipartThresholdBytes {
            try await uploadFileMultipart(
                localURL: localURL,
                fileSize: fileSize,
                bucket: bucket,
                key: key,
                contentType: contentType,
                onProgress: onProgress
            )
            return
        }

        try await uploadFileSinglePut(
            localURL: localURL,
            bucket: bucket,
            key: key,
            contentType: contentType,
            onProgress: onProgress
        )
    }

    private func uploadFileSinglePut(
        localURL: URL,
        bucket: String,
        key: String,
        contentType: String?,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void
    ) async throws {
        var headers: [String: String] = [:]
        if let contentType, !contentType.isEmpty {
            headers["Content-Type"] = contentType
        } else {
            headers["Content-Type"] = "application/octet-stream"
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: localURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        for attempt in 0..<2 {
            let route = effectiveEndpointAndRegion(for: bucket, isListBuckets: false)
            let components = try AWSV4Signer.buildRequestComponents(
                endpoint: route.endpoint,
                bucket: bucket,
                key: key,
                queryItems: [],
                forcePathStyle: connection.forcePathStyle
            )
            let isHTTPS = (components.url.scheme?.lowercased() == "https")
            let payloadSHA: String
            if !isHTTPS || fileSize <= 16 * 1024 * 1024 {
                payloadSHA = (try? AWSV4Signer.sha256Hex(fileURL: localURL)) ?? "UNSIGNED-PAYLOAD"
            } else {
                payloadSHA = "UNSIGNED-PAYLOAD"
            }

            var request = URLRequest(url: components.url)
            request.httpMethod = "PUT"
            for (k, v) in headers {
                request.setValue(v, forHTTPHeaderField: k)
            }
            AWSV4Signer.signRequest(
                &request,
                components: components,
                accessKey: connection.accessKey,
                secretKey: secretKey,
                region: route.region,
                payloadSHA256: payloadSHA,
                sessionToken: sessionToken
            )

            let taskBox = TaskBox()
            let (data, response) = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), Error>) in
                    let uploadTask = session.uploadTask(with: request, fromFile: localURL)
                    taskBox.set(uploadTask)
                    delegate.registerUploadTask(
                        taskIdentifier: uploadTask.taskIdentifier,
                        onProgress: onProgress,
                        onComplete: { result in
                            continuation.resume(with: result)
                        }
                    )
                    uploadTask.resume()
                }
            } onCancel: {
                taskBox.cancel()
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                throw S3Error.networkError("无效的响应类型")
            }
            if attempt == 0,
               !(200...299).contains(httpResponse.statusCode),
               let redirected = extractRedirectRoute(
                   response: httpResponse,
                   data: data,
                   bucket: bucket,
                   currentEndpoint: route.endpoint,
                   currentRegion: route.region
               ) {
                setBucketRouteOverride(redirected, for: bucket)
                continue
            }
            try validateHTTPResponse(httpResponse, data: data)
            return
        }
    }

    // MARK: - Multipart Upload & Abort Cleanup

    public func createMultipartUpload(bucket: String, key: String, contentType: String?) async throws -> String {
        let headers = ["Content-Type": (contentType?.isEmpty == false ? contentType! : "application/octet-stream")]
        let (data, response) = try await performDataRequest(
            method: "POST",
            bucket: bucket,
            key: key,
            queryItems: [("uploads", "")],
            headers: headers,
            body: Data()
        )
        try validateHTTPResponse(response, data: data)
        return try S3XMLParser.parseInitiateMultipartUpload(data)
    }

    public func uploadPart(
        bucket: String,
        key: String,
        uploadId: String,
        partNumber: Int,
        data: Data
    ) async throws -> String {
        var lastError: Error?
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                let (respData, response) = try await performDataRequest(
                    method: "PUT",
                    bucket: bucket,
                    key: key,
                    queryItems: [("partNumber", "\(partNumber)"), ("uploadId", uploadId)],
                    headers: [:],
                    body: data
                )
                try validateHTTPResponse(response, data: respData)
                let etag = response.value(forHTTPHeaderField: "ETag") ?? "\"part-\(partNumber)\""
                return etag
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if attempt < 2 {
                    try await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
                }
            }
        }
        throw lastError ?? S3Error.networkError("分片 \(partNumber) 上传失败")
    }

    public func completeMultipartUpload(
        bucket: String,
        key: String,
        uploadId: String,
        parts: [(partNumber: Int, etag: String)]
    ) async throws {
        let sorted = parts.sorted { $0.partNumber < $1.partNumber }
        var xml = "<CompleteMultipartUpload>"
        for part in sorted {
            xml += "<Part><PartNumber>\(part.partNumber)</PartNumber><ETag>\(S3XMLParser.xmlEscape(part.etag))</ETag></Part>"
        }
        xml += "</CompleteMultipartUpload>"

        let (data, response) = try await performDataRequest(
            method: "POST",
            bucket: bucket,
            key: key,
            queryItems: [("uploadId", uploadId)],
            headers: ["Content-Type": "application/xml"],
            body: Data(xml.utf8)
        )
        try validateHTTPResponse(response, data: data)
        try S3XMLParser.validateExpectedRootElement(data, expectedRootName: "CompleteMultipartUploadResult")
    }

    public func abortMultipartUpload(bucket: String, key: String, uploadId: String) async throws {
        let (data, response) = try await performDataRequest(
            method: "DELETE",
            bucket: bucket,
            key: key,
            queryItems: [("uploadId", uploadId)],
            headers: [:],
            body: Data()
        )
        try validateHTTPResponse(response, data: data)
    }

    public static func effectiveMultipartChunkSize(
        fileSize: Int64,
        preferredChunkBytes: Int,
        maxParts: Int = 10_000
    ) -> Int {
        let baseChunk = max(1024, preferredChunkBytes)
        guard fileSize > 0, maxParts > 0 else { return baseChunk }
        let minRequired = (fileSize + Int64(maxParts) - 1) / Int64(maxParts)
        if minRequired <= Int64(baseChunk) {
            return baseChunk
        }
        let oneMiB: Int64 = 1024 * 1024
        let aligned = ((minRequired + oneMiB - 1) / oneMiB) * oneMiB
        return Int(min(Int64(Int.max), aligned))
    }

    private func uploadFileMultipart(
        localURL: URL,
        fileSize: Int64,
        bucket: String,
        key: String,
        contentType: String?,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void
    ) async throws {
        let uploadId = try await createMultipartUpload(bucket: bucket, key: key, contentType: contentType)
        var uploadedBytes: Int64 = 0

        do {
            let handle = try FileHandle(forReadingFrom: localURL)
            defer { try? handle.close() }

            let chunkSize = Self.effectiveMultipartChunkSize(fileSize: fileSize, preferredChunkBytes: multipartChunkBytes)
            let totalParts = max(1, Int((fileSize + Int64(chunkSize) - 1) / Int64(chunkSize)))
            var completedParts: [(partNumber: Int, etag: String)] = []
            completedParts.reserveCapacity(totalParts)

            onProgress(0, fileSize)

            try await withThrowingTaskGroup(of: (Int, String, Int64).self) { group in
                var nextPartNumber = 1
                var activeCount = 0
                let maxPartConcurrency = 3

                func enqueueNextPartIfAvailable() throws -> Bool {
                    guard nextPartNumber <= totalParts else { return false }
                    let partNumber = nextPartNumber
                    nextPartNumber += 1
                    guard let chunkData = try handle.read(upToCount: chunkSize), !chunkData.isEmpty else {
                        return false
                    }
                    group.addTask {
                        let etag = try await self.uploadPart(
                            bucket: bucket,
                            key: key,
                            uploadId: uploadId,
                            partNumber: partNumber,
                            data: chunkData
                        )
                        return (partNumber, etag, Int64(chunkData.count))
                    }
                    activeCount += 1
                    return true
                }

                while activeCount < maxPartConcurrency {
                    if !(try enqueueNextPartIfAvailable()) { break }
                }

                while let (partNumber, etag, partBytes) = try await group.next() {
                    activeCount -= 1
                    completedParts.append((partNumber, etag))
                    uploadedBytes += partBytes
                    onProgress(min(fileSize, uploadedBytes), fileSize)

                    _ = try enqueueNextPartIfAvailable()
                }
            }

            try Task.checkCancellation()
            guard uploadedBytes == fileSize, completedParts.count == totalParts else {
                throw S3Error.networkError("源文件在上传过程中大小发生变化（预期 \(fileSize) 字节，实际读取 \(uploadedBytes) 字节），已中止上传")
            }
            try await completeMultipartUpload(
                bucket: bucket,
                key: key,
                uploadId: uploadId,
                parts: completedParts
            )
            onProgress(fileSize, fileSize)
        } catch {
            // Execute AbortMultipartUpload in an uncanceled detached task so residue parts are always cleaned up!
            await Task.detached(priority: .utility) {
                try? await self.abortMultipartUpload(bucket: bucket, key: key, uploadId: uploadId)
            }.value
            throw error
        }
    }

    public func downloadFile(
        bucket: String,
        key: String,
        destinationURL: URL,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void
    ) async throws {
        var isExistingDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: destinationURL.path, isDirectory: &isExistingDir), isExistingDir.boolValue {
            throw S3Error.networkError("下载目标路径为已存在的目录，无法覆盖写入: \(destinationURL.path)")
        }

        // Ensure parent directory exists
        let parentDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        for attempt in 0..<2 {
            let route = effectiveEndpointAndRegion(for: bucket, isListBuckets: false)
            let components = try AWSV4Signer.buildRequestComponents(
                endpoint: route.endpoint,
                bucket: bucket,
                key: key,
                queryItems: [],
                forcePathStyle: connection.forcePathStyle
            )
            var request = URLRequest(url: components.url)
            request.httpMethod = "GET"
            AWSV4Signer.signRequest(
                &request,
                components: components,
                accessKey: connection.accessKey,
                secretKey: secretKey,
                region: route.region,
                payloadSHA256: AWSV4Signer.sha256Hex(Data()),
                sessionToken: sessionToken
            )

            let taskBox = TaskBox()
            let (response, errorBodyData) = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(URLResponse, Data?), Error>) in
                    let downloadTask = session.downloadTask(with: request)
                    taskBox.set(downloadTask)
                    delegate.registerDownloadTask(
                        taskIdentifier: downloadTask.taskIdentifier,
                        destinationURL: destinationURL,
                        onProgress: onProgress,
                        onComplete: { result in
                            continuation.resume(with: result)
                        }
                    )
                    downloadTask.resume()
                }
            } onCancel: {
                taskBox.cancel()
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                throw S3Error.networkError("无效的下载响应类型")
            }
            if attempt == 0,
               !(200...299).contains(httpResponse.statusCode),
               let redirected = extractRedirectRoute(
                   response: httpResponse,
                   data: errorBodyData ?? Data(),
                   bucket: bucket,
                   currentEndpoint: route.endpoint,
                   currentRegion: route.region
               ) {
                setBucketRouteOverride(redirected, for: bucket)
                continue
            }
            if !(200...299).contains(httpResponse.statusCode) {
                try validateHTTPResponse(httpResponse, data: errorBodyData ?? Data())
            }
            return
        }
    }

    // MARK: - Single & Batch Delete (with Content-MD5 and Fallback)

    public func deleteObject(bucket: String, key: String) async throws {
        let (data, response) = try await performDataRequest(
            method: "DELETE",
            bucket: bucket,
            key: key,
            queryItems: [],
            headers: [:],
            body: Data()
        )
        try validateHTTPResponse(response, data: data)
    }

    public func deleteObjects(bucket: String, keys: [String]) async throws {
        guard !keys.isEmpty else { return }

        if keys.count == 1, let singleKey = keys.first {
            try await deleteObject(bucket: bucket, key: singleKey)
            return
        }

        let batchSize = 1000
        for startIndex in stride(from: 0, to: keys.count, by: batchSize) {
            try Task.checkCancellation()
            let endIndex = min(startIndex + batchSize, keys.count)
            let chunk = Array(keys[startIndex..<endIndex])

            var xml = "<Delete><Quiet>false</Quiet>"
            for key in chunk {
                xml += "<Object><Key>\(S3XMLParser.xmlEscape(key))</Key></Object>"
            }
            xml += "</Delete>"

            let bodyData = Data(xml.utf8)
            let contentMD5 = AWSV4Signer.md5Base64(bodyData)

            do {
                let (data, response) = try await performDataRequest(
                    method: "POST",
                    bucket: bucket,
                    key: nil,
                    queryItems: [("delete", "")],
                    headers: [
                        "Content-Type": "application/xml",
                        "Content-MD5": contentMD5
                    ],
                    body: bodyData
                )
                try validateHTTPResponse(response, data: data)

                let partialErrors = try S3XMLParser.parseDeleteResult(data)
                if !partialErrors.isEmpty {
                    throw S3Error.partialDeleteFailure(partialErrors)
                }
            } catch let error as S3Error {
                // Some providers (e.g. Google Cloud Storage XML API) reject POST ?delete with 501 / 405.
                // Gracefully fall back to bounded concurrent single-object DELETE calls.
                if case .httpError(let statusCode, let code, _) = error,
                   (statusCode == 501 || statusCode == 405 || code == "NotImplemented" || code == "MethodNotAllowed") {
                    try await fallbackSequentialDelete(bucket: bucket, keys: Array(keys[startIndex..<keys.count]))
                    return
                }
                throw error
            }
        }
    }

    private func fallbackSequentialDelete(bucket: String, keys: [String]) async throws {
        var failures: [(key: String, code: String, message: String)] = []
        let maxConcurrency = 4

        try await withThrowingTaskGroup(of: (String, (code: String, message: String)?).self) { group in
            var iterator = keys.makeIterator()
            var active = 0

            func enqueueNext() -> Bool {
                guard let key = iterator.next() else { return false }
                active += 1
                group.addTask {
                    do {
                        try await self.deleteObject(bucket: bucket, key: key)
                        return (key, nil)
                    } catch let err as S3Error {
                        if case .httpError(_, let code, let message) = err {
                            return (key, (code, message))
                        }
                        return (key, ("DeleteError", err.localizedDescription))
                    } catch {
                        return (key, ("DeleteError", error.localizedDescription))
                    }
                }
                return true
            }

            while active < maxConcurrency {
                if !enqueueNext() { break }
            }

            while let (key, errTuple) = try await group.next() {
                active -= 1
                if let errTuple {
                    failures.append((key: key, code: errTuple.code, message: errTuple.message))
                }
                _ = enqueueNext()
            }
        }

        if !failures.isEmpty {
            throw S3Error.partialDeleteFailure(failures)
        }
    }

    // MARK: - Internal Helpers

    private func effectiveEndpointAndRegion(for bucket: String?, isListBuckets: Bool) -> (endpoint: String, region: String) {
        if isListBuckets {
            let trimmed = connection.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: trimmed), let host = url.host?.lowercased() {
                // Tencent Cloud COS regional domains do not support GetService (ListBuckets);
                // queries for all buckets must target the global service domain.
                if host.hasSuffix(".myqcloud.com") && host.hasPrefix("cos.") && host != "service.cos.myqcloud.com" {
                    let scheme = url.scheme ?? "https"
                    return ("\(scheme)://service.cos.myqcloud.com", connection.region)
                }
            }
            return (connection.endpoint, connection.region)
        }

        if let bucket, !bucket.isEmpty {
            routeLock.lock()
            let override = bucketRouteOverrides[bucket]
            routeLock.unlock()
            if let override {
                return override
            }
        }

        return (connection.endpoint, connection.region)
    }

    private func setBucketRouteOverride(_ route: (endpoint: String, region: String), for bucket: String) {
        routeLock.lock()
        bucketRouteOverrides[bucket] = route
        routeLock.unlock()
    }

    private func extractRedirectRoute(
        response: HTTPURLResponse,
        data: Data,
        bucket: String,
        currentEndpoint: String,
        currentRegion: String
    ) -> (endpoint: String, region: String)? {
        let status = response.statusCode
        guard status == 301 || status == 307 || status == 400 || status == 403 else { return nil }

        var headerRegion: String?
        var headerLocation: String?
        for (rawKey, rawValue) in response.allHeaderFields {
            guard let k = rawKey as? String, let v = rawValue as? String else { continue }
            let lower = k.lowercased()
            let trimmedVal = v.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedVal.isEmpty else { continue }
            if lower == "x-amz-bucket-region" {
                headerRegion = trimmedVal
            } else if lower == "location" {
                headerLocation = trimmedVal
            }
        }

        let parsedError = S3XMLParser.parseErrorDetails(data)
        let redirectCodes: Set<String> = [
            "PermanentRedirect",
            "AuthorizationHeaderMalformed",
            "BucketRegionError",
            "TemporaryRedirect",
            "IllegalLocationConstraintException"
        ]
        let hasRedirectErrorCode = parsedError.map { redirectCodes.contains($0.code) } ?? false
        let hasRegionHint = (headerRegion != nil && headerRegion != currentRegion) || (parsedError?.region != nil)
        guard hasRedirectErrorCode || hasRegionHint || status == 301 || status == 307 else {
            return nil
        }

        let currentURL = URL(string: currentEndpoint.trimmingCharacters(in: .whitespacesAndNewlines))
        let currentScheme = currentURL?.scheme ?? "https"

        var targetEndpoint = currentEndpoint
        if let rawEndpointHint = parsedError?.endpoint ?? headerLocation {
            let candidateString = rawEndpointHint.contains("://") ? rawEndpointHint : "\(currentScheme)://\(rawEndpointHint)"
            if let hintURL = URL(string: candidateString), let rawHost = hintURL.host, !rawHost.isEmpty {
                var cleanHost = rawHost
                let bucketPrefix = "\(bucket.lowercased())."
                if !connection.forcePathStyle && cleanHost.lowercased().hasPrefix(bucketPrefix) {
                    cleanHost = String(cleanHost.dropFirst(bucketPrefix.count))
                }
                let scheme = hintURL.scheme ?? currentScheme
                if let port = hintURL.port {
                    targetEndpoint = "\(scheme)://\(cleanHost):\(port)"
                } else {
                    targetEndpoint = "\(scheme)://\(cleanHost)"
                }
            }
        }

        let inferredFromTarget = ConnectionProfile.inferRegion(fromEndpoint: targetEndpoint)
        let targetRegion = headerRegion
            ?? parsedError?.region
            ?? inferredFromTarget
            ?? currentRegion

        if targetEndpoint == currentEndpoint,
           targetRegion != currentRegion,
           let host = currentURL?.host?.lowercased(),
           host.hasSuffix(".amazonaws.com") || host.hasSuffix(".amazonaws.com.cn") {
            let suffix = host.hasSuffix(".amazonaws.com.cn") ? "amazonaws.com.cn" : "amazonaws.com"
            targetEndpoint = "https://s3.\(targetRegion).\(suffix)"
        }

        if targetEndpoint == currentEndpoint && targetRegion == currentRegion {
            return nil
        }
        return (targetEndpoint, targetRegion)
    }

    private func performDataRequest(
        method: String,
        bucket: String?,
        key: String?,
        queryItems: [(String, String)],
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let isListBuckets = (method == "GET" && (bucket == nil || bucket?.isEmpty == true))
        let payloadHash = AWSV4Signer.sha256Hex(body ?? Data())

        for attempt in 0..<2 {
            let route = effectiveEndpointAndRegion(for: bucket, isListBuckets: isListBuckets)
            let components = try AWSV4Signer.buildRequestComponents(
                endpoint: route.endpoint,
                bucket: bucket,
                key: key,
                queryItems: queryItems,
                forcePathStyle: connection.forcePathStyle
            )

            var request = URLRequest(url: components.url)
            request.httpMethod = method
            request.httpBody = body
            for (k, v) in headers {
                request.setValue(v, forHTTPHeaderField: k)
            }

            AWSV4Signer.signRequest(
                &request,
                components: components,
                accessKey: connection.accessKey,
                secretKey: secretKey,
                region: route.region,
                payloadSHA256: payloadHash,
                sessionToken: sessionToken
            )

            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                if (error as NSError).code == NSURLErrorCancelled {
                    throw CancellationError()
                }
                throw S3Error.networkError(error.localizedDescription)
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                throw S3Error.networkError("无效的 HTTP 响应")
            }

            if attempt == 0,
               let bucket, !bucket.isEmpty,
               !(200...299).contains(httpResponse.statusCode),
               let redirected = extractRedirectRoute(
                   response: httpResponse,
                   data: data,
                   bucket: bucket,
                   currentEndpoint: route.endpoint,
                   currentRegion: route.region
               ) {
                setBucketRouteOverride(redirected, for: bucket)
                continue
            }

            return (data, httpResponse)
        }

        throw S3Error.networkError("请求重定向重试失败")
    }

    private func validateHTTPResponse(
        _ response: HTTPURLResponse,
        data: Data,
        acceptedCodes: Set<Int> = Set(200...299)
    ) throws {
        guard !acceptedCodes.contains(response.statusCode) else { return }
        if let parsedError = S3XMLParser.parseError(data) {
            throw S3Error.httpError(
                statusCode: response.statusCode,
                code: parsedError.code,
                message: parsedError.message
            )
        }
        let bodyText = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        throw S3Error.httpError(
            statusCode: response.statusCode,
            code: HTTPURLResponse.localizedString(forStatusCode: response.statusCode),
            message: String(bodyText.prefix(200))
        )
    }

    private func looksBinary(_ data: Data) -> Bool {
        let sample = data.prefix(4096)
        return sample.contains(0x00)
    }
}

// MARK: - Thread-Safe URLSession Delegate & Task Holder

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?

    func set(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let t = task
        lock.unlock()
        t?.cancel()
    }
}

private final class S3SessionDelegate: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct UploadEntry {
        let onProgress: @Sendable (Int64, Int64) -> Void
        let onComplete: @Sendable (Result<(Data, URLResponse), Error>) -> Void
        var responseData = Data()
        var lastReportTime: TimeInterval = 0
    }

    private struct DownloadEntry {
        let destinationURL: URL
        let onProgress: @Sendable (Int64, Int64) -> Void
        let onComplete: @Sendable (Result<(URLResponse, Data?), Error>) -> Void
        var moveError: Error?
        var errorBodyData: Data?
        var lastReportTime: TimeInterval = 0
    }

    private let allowInsecureSSL: Bool
    private let lock = NSLock()
    private var uploads: [Int: UploadEntry] = [:]
    private var downloads: [Int: DownloadEntry] = [:]

    init(allowInsecureSSL: Bool) {
        self.allowInsecureSSL = allowInsecureSSL
    }

    func registerUploadTask(
        taskIdentifier: Int,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void,
        onComplete: @Sendable @escaping (Result<(Data, URLResponse), Error>) -> Void
    ) {
        lock.lock()
        uploads[taskIdentifier] = UploadEntry(onProgress: onProgress, onComplete: onComplete)
        lock.unlock()
    }

    func registerDownloadTask(
        taskIdentifier: Int,
        destinationURL: URL,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void,
        onComplete: @Sendable @escaping (Result<(URLResponse, Data?), Error>) -> Void
    ) {
        lock.lock()
        downloads[taskIdentifier] = DownloadEntry(
            destinationURL: destinationURL,
            onProgress: onProgress,
            onComplete: onComplete
        )
        lock.unlock()
    }

    // Prevent URLSession from following 301/307 redirects with stale SigV4 Authorization headers;
    // S3Service intercepts redirects and re-signs against the resolved region/endpoint.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    // Per-connection self-signed SSL trust handling
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if allowInsecureSSL,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        var callback: (@Sendable (Int64, Int64) -> Void)?

        lock.lock()
        if var entry = uploads[task.taskIdentifier] {
            let isComplete = totalBytesExpectedToSend > 0 && totalBytesSent >= totalBytesExpectedToSend
            if isComplete || now - entry.lastReportTime >= 0.1 {
                entry.lastReportTime = now
                uploads[task.taskIdentifier] = entry
                callback = entry.onProgress
            }
        }
        lock.unlock()

        callback?(totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if var entry = uploads[dataTask.taskIdentifier] {
            entry.responseData.append(data)
            uploads[dataTask.taskIdentifier] = entry
        }
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        var callback: (@Sendable (Int64, Int64) -> Void)?

        lock.lock()
        if var entry = downloads[downloadTask.taskIdentifier] {
            let isComplete = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
            if isComplete || now - entry.lastReportTime >= 0.1 {
                entry.lastReportTime = now
                downloads[downloadTask.taskIdentifier] = entry
                callback = entry.onProgress
            }
        }
        lock.unlock()

        callback?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // CRITICAL: Inspect HTTP status before touching destinationURL, and move synchronously before delegate returns!
        lock.lock()
        let entry = downloads[downloadTask.taskIdentifier]
        lock.unlock()

        guard let destinationURL = entry?.destinationURL else { return }

        if let httpResp = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(httpResp.statusCode) {
            var errData = Data()
            if let handle = try? FileHandle(forReadingFrom: location) {
                errData = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
                try? handle.close()
            }
            lock.lock()
            if var updated = downloads[downloadTask.taskIdentifier] {
                updated.errorBodyData = errData
                downloads[downloadTask.taskIdentifier] = updated
            }
            lock.unlock()
            return
        }

        let uniqueSuffix = String(UUID().uuidString.prefix(8))
        let tempPartURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destinationURL.lastPathComponent).\(uniqueSuffix).s3part")
        let fm = FileManager.default

        do {
            try fm.moveItem(at: location, to: tempPartURL)
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: tempPartURL)
            } else {
                try fm.moveItem(at: tempPartURL, to: destinationURL)
            }
        } catch {
            try? fm.removeItem(at: tempPartURL)
            lock.lock()
            if var updated = downloads[downloadTask.taskIdentifier] {
                updated.moveError = error
                downloads[downloadTask.taskIdentifier] = updated
            }
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let uploadEntry = uploads.removeValue(forKey: task.taskIdentifier)
        let downloadEntry = downloads.removeValue(forKey: task.taskIdentifier)
        lock.unlock()

        if let uploadEntry {
            if let error {
                if (error as NSError).code == NSURLErrorCancelled {
                    uploadEntry.onComplete(.failure(CancellationError()))
                } else {
                    uploadEntry.onComplete(.failure(S3Error.networkError(error.localizedDescription)))
                }
            } else if let response = task.response {
                uploadEntry.onComplete(.success((uploadEntry.responseData, response)))
            } else {
                uploadEntry.onComplete(.failure(S3Error.networkError("上传无响应")))
            }
        }

        if let downloadEntry {
            if let error {
                if (error as NSError).code == NSURLErrorCancelled {
                    downloadEntry.onComplete(.failure(CancellationError()))
                } else {
                    downloadEntry.onComplete(.failure(S3Error.networkError(error.localizedDescription)))
                }
            } else if let response = task.response,
                      let httpResp = response as? HTTPURLResponse,
                      !(200...299).contains(httpResp.statusCode) {
                downloadEntry.onComplete(.success((response, downloadEntry.errorBodyData)))
            } else if let moveError = downloadEntry.moveError {
                downloadEntry.onComplete(.failure(S3Error.networkError("写入本地文件失败: \(moveError.localizedDescription)")))
            } else if let response = task.response {
                downloadEntry.onComplete(.success((response, nil)))
            } else {
                downloadEntry.onComplete(.failure(S3Error.networkError("下载无响应")))
            }
        }
    }
}
